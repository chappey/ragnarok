package gpu

import "base:intrinsics"
import "lib:math"

/*
The backend without a graphics card, up to where triangles are on the screen. Each draw goes through these steps:

  1. All vertices are moved to where the camera sees them, and it is noted which sides of the picture they are beyond.
  2. Triangles that are out of sight are left out, and those that reach behind the camera or far outside are cut.
  3. Those that show their back, or lie between the middles of pixels, are left out.
  4. The others go into the bins of the tiles that they touch, and raster.odin draws tile after tile.

What is made for all vertices is only the place. The rest waits until a triangle needs it, which with a closed body half
of them never do. An emulator makes numbers with a point ten times as slow as whole ones, so there are few of them.
*/

@(private)
DEPTH_FAR :: 1 << 30 // depths are whole numbers from 0 to this, which goes evenly over the screen as z / w does
@(private)
SUBPIXELS :: 16 // 28.4
@(private)
TILE :: 64 // our choice: its colors and depths fit into the first cache of a processor
BLOCK :: 8 // pixels: what is hidden is looked up for that many together
@(private)
TILES_MOST :: (SIDE_MOST / TILE) * (SIDE_MOST / TILE)
@(private)
CLIPPED_MOST :: 2048 // our choice: vertices that cutting has made and no tile has drawn yet
@(private)
CORNERS_MOST :: 3 + len(Clip_Plane) // each plane adds one at most
@(private)
BATCH_MOST :: 8192 // our choice: triangles in bins at once
@(private)
NODES_MOST :: 32768 // our choice: places in bins at once
@(private)
GUARD :: 4 // times the half of the picture: a triangle is only cut if it reaches further
#assert(SIDE_MOST * (1 + GUARD) / 2 <= 1 << 14) // see raster.odin

// A vertex on its way
@(private)
Point :: struct {
	clip:     Four, // x, y, z, w
	world:    Four, // and u, in 65536ths of a texel
	normal:   Four,
	tint:     Four, // and how opaque
	shadow:   Four, // the place in the picture that the sun has: x and y in 65536ths of its pixels, and the depth. And v
	lit:      Values,
	dark:     Values, // in the shadow of something, with x and y in the picture of the sun in place of u and v
	depth:    i32, // from the sun
	x, y:     i32, // on the screen, in SUBPIXELS
	z:        i32,
	by_w:     f32,
	outside:  u16, // the sides of the picture that it is beyond, as bits. See LEFT_OR_BELOW
	state:    u8, // what of it is there
	past_sun: u8, // the sides of the picture of the sun that it is beyond, as bits
}

@(private)
FINISHED :: 1 // world, normal, tint and shadow
@(private)
LIT :: 2

/*
What goes over a triangle, as whole numbers and in the order in which the loops over pixels want them: red and green of the
light, its blue and that of the glow, red and green of the glow, then u and v.
*/
@(private)
Values :: [8]i32

// Sides of the picture that a point is beyond, as bits
@(private)
LEFT_OR_BELOW :: 0b0000_0111 // x, y or z is below -w
@(private)
NO_W :: 0b0000_1000
@(private)
RIGHT_OR_ABOVE :: 0b0111_0000 // x, y or z is above w
@(private)
BEYOND_DEPTH :: 0b0100_0100 | NO_W
@(private)
BEYOND_GUARD :: 0b1000_0000

@(private)
Triangle :: struct {
	points:         [3]u32,
	edge_x, edge_y: [3]i32, // how the distance from each edge grows, for one subpixel to the right or down
	edge:           [3]i64, // and what it is at the top left of the picture. Edge i is across from point i
	area:           i64, // twice, in square subpixels
	x0, y0, x1, y1: i32, // the pixels that it can touch, with the last
	z_least:        i32,
	is_even:        bool, // all that it has goes evenly over the screen, as it is small enough. See plane_begin
}

@(private)
Node :: struct {
	triangle, next: u32, // the second plus 1
}

@(private)
Soft :: struct {
	points:         [VERTICES_MOST + CLIPPED_MOST]Point,
	point_count:    int, // with those from cutting
	triangles:      [BATCH_MOST]Triangle,
	triangle_count: int,
	nodes:          [NODES_MOST]Node,
	node_count:     int,
	first, last:    [TILES_MOST]u32, // nodes of each tile, plus 1
	tile_columns:   int,
	tiles_low, tiles_high: [2]int, // those that have some
	corners:        Corners,

	// Of the pass
	target:  ^Target_Slot,
	colors:  bool, // it has some, and the pipeline draws them
	writes_depth: bool,
	mixes:   bool, // colors are not simply put there. See patch_mix
	lights_points: bool, // light goes from vertex to vertex on triangles of any size
	bias_slope, bias: i64, // of the depth: in 256ths of what it changes by from pixel to pixel, and in units of it
	is_dull: bool, // nothing on it shines, so there is no small highlight that less exact light would lose
	even_most: i32, // pixels: up to here a triangle can be even
	sampling: Sampling, // of the patch that is drawn

	// Of the draw
	frame:         ^Frame,
	pipeline:      ^Pipeline_Slot,
	texture:       ^Texture_Slot,
	shadows:       ^Target_Slot,
	material:      Material,
	vertices:      []Vertex,
	vertex_from:   int, // the first that is used
	tinted:        bool,
	seen:          Four_By_Four, // from the model to the picture
	placed:        Four_By_Four, // from the model to the world
	turned:        Four_By_Four, // the same for normals
	sunned:        Four_By_Four, // from the world to the picture of the sun
	sun_lift:      f32, // how far above a surface the sun is asked, so that nothing is in its own shadow
	view_scale, view_move: Four, // from -1 to 1 to pixels
	flushed_us:    u64,

	// Of the material
	base:            Four,
	alpha_squared, mirror_edge, shine_strength: f32,
	shine_doublings: int,
	alpha, alpha_edge: u32, // of 256

	tones: [TONES]f32, // see tone
}

@(private)
soft_submit :: proc "contextless" (c: ^Context, cmds: []Cmd) -> Error {
	s := c.soft
	s.target, s.frame, s.pipeline, s.texture = nil, nil, nil, nil
	@(static, rodata) PLAIN := Uniforms {
		model = {
			1, 0, 0, 0,
			0, 1, 0, 0,
			0, 0, 1, 0,
			0, 0, 0, 1,
		},
		material = MATERIAL,
	}
	uniforms := &PLAIN
	for &cmd in cmds {
		switch &v in cmd {
		case Begin_Pass:
			if s.target != nil {
				return .Bad_Order
			}
			s.target = target_find(c, v.target)
			if s.target == nil {
				return .Bad_Handle
			}
			if !v.keeps {
				began := clock_read(c)
				target_clear(s.target, v)
				c.stats.clear_us += clock_read(c) - began
			}
		case End_Pass:
			if s.target == nil {
				return .Bad_Order
			}
			if s.target.color == nil {
				began := clock_read(c)
				target_measure(s.target)
				c.stats.shadow_us += clock_read(c) - began
			}
			s.target = nil
		case Pipeline:
			s.pipeline = pipeline_find(c, v)
			if s.pipeline == nil {
				return .Bad_Handle
			}
		case Set_Frame:
			slot := buffer_find(c, Buffer(v), .Uniform)
			if slot == nil {
				return .Bad_Handle
			}
			s.frame = slot.frame
		case Uniforms: uniforms = &v
		case Texture:
			s.texture = texture_find(c, v)
			if s.texture == nil && v != 0 {
				return .Bad_Handle
			}
		case Draw:
			if s.target == nil || s.pipeline == nil || s.frame == nil {
				return .Bad_Order
			}
			began := clock_read(c)
			s.flushed_us = 0
			draw(c, &v, uniforms) or_return
			took := clock_read(c) - began
			if s.target.color == nil {
				c.stats.shadow_us += took
			} else {
				c.stats.raster_us += s.flushed_us
				c.stats.transform_us += took - s.flushed_us
			}
		}
	}
	return .None if s.target == nil else .Bad_Order
}

@(private)
draw :: proc "contextless" (c: ^Context, d: ^Draw, uniforms: ^Uniforms) -> Error {
	s := c.soft
	vertices, indices := buffer_find(c, d.vertices, .Vertex), buffer_find(c, d.indices, .Index)
	if vertices == nil || indices == nil {
		return .Bad_Handle
	}
	if indices.last >= len(vertices.vertices) {
		return .Bad_Index
	}
	count := d.count if d.count >= 0 else len(indices.indices) - d.first
	if d.first < 0 || count < 0 || count % 3 != 0 || d.first > len(indices.indices) || count > len(indices.indices) - d.first {
		return .Bad_Size
	}
	if count == 0 {
		return .None
	}
	s.colors = s.target.color != nil && s.pipeline.shading != .Shadow_Pass
	s.writes_depth = !s.pipeline.no_depth_write && !s.pipeline.no_depth_test && !s.pipeline.blend && uniforms.material.alpha_edge <= 0
	s.mixes = !s.writes_depth
	s.lights_points = s.pipeline.shading == .Gouraud
	s.bias_slope, s.bias = i64(s.pipeline.depth_bias * 256), i64(s.pipeline.depth_bias * (DEPTH_FAR / 4096))
	s.is_dull = s.pipeline.shading == .Flat || uniforms.material.roughness >= 0.5 // our choice
	// Where a texture is clamped its place stops and does not go evenly any more, which only small ones may pass over.
	s.even_most = MEDIUM if !s.colors || s.is_dull && (s.texture == nil || s.texture.wrap != .Clamp) else SMALL
	matrix_all := s.frame.view_projection * uniforms.model
	c.stats.draws += 1
	if s.colors {
		c.stats.triangles_in += count / 3
	}
	if !math.frustum_touches_box(math.frustum_planes(matrix_all), {vertices.low, vertices.high}) {
		c.stats.draws_culled += 1
		return .None
	}
	s.seen, s.placed = columns_of(matrix_all), columns_of(uniforms.model)
	s.material, s.vertices, s.tinted = uniforms.material, vertices.vertices, vertices.tinted
	s.shadows = nil
	if s.colors {
		s.turned = columns_of(normal_matrix(uniforms.model))
		material_ready(s)
		if sun := target_find(c, s.frame.shadows); sun != nil && sun != s.target && sun.color == nil && sun.width > 2 && sun.height > 2 {
			s.shadows = sun
			w, h := f32(sun.width) * 32768, f32(sun.height) * 32768
			to_pixels := Mat4{
				w, 0, 0, w - 32768, // a pixel is where its middle is
				0, -h, 0, h - 32768,
				0, 0, DEPTH_FAR / 2, DEPTH_FAR / 2,
				0, 0, 0, 1,
			}
			m := s.frame.shadow_matrix
			s.sunned = columns_of(to_pixels * m)
			s.sun_lift = 1.5 * 2 / (f32(sun.width) * root(max(dot3({m[0, 0], m[0, 1], m[0, 2]}, {m[0, 0], m[0, 1], m[0, 2]}), 1e-12))) // our choice: 1.5 pixels of its picture
		}
	}
	w, h := f32(s.target.width) * SUBPIXELS / 2, f32(s.target.height) * SUBPIXELS / 2
	s.view_scale = {w, -h, DEPTH_FAR / 2, 0}
	s.view_move = {w + PLACE_UP, h + PLACE_UP, DEPTH_FAR / 2, 0}
	s.tile_columns = (s.target.width + TILE - 1) / TILE
	batch_clear(s)

	points_place(s, indices.first, indices.last)
	c.stats.vertices += indices.last - indices.first + 1
	list := indices.indices[d.first:][:count]
	for i := 0; i < count; i += 3 {
		a, b, e := list[i], list[i + 1], list[i + 2]
		outside_a, outside_b, outside_e := s.points[a].outside, s.points[b].outside, s.points[e].outside
		if outside_a & outside_b & outside_e & (LEFT_OR_BELOW | RIGHT_OR_ABOVE | NO_W) != 0 {
			continue
		}
		if (outside_a | outside_b | outside_e) & (BEYOND_DEPTH | BEYOND_GUARD) != 0 {
			c.stats.triangles_clipped += 1
			triangle_clip(c, {a, b, e})
			continue
		}
		triangle_add(c, a, b, e)
	}
	batch_flush(c)
	return .None
}

@(private)
PLACE_UP :: 1 << 18 // added to all places while they are made whole numbers, which then rounds all of them the same way

// Where all vertices are in the picture
@(private)
points_place :: proc "contextless" (s: ^Soft, first, last: int) {
	seen := s.seen
	for v, i in s.vertices[first:last + 1] {
		p := &s.points[first + i]
		p.clip = point_transform(&seen, v.position)
		p.state = 0
		point_project(s, p)
	}
	s.point_count = VERTICES_MOST
}

@(private)
point_project :: #force_inline proc "contextless" (s: ^Soft, p: ^Point) {
	EPSILON :: 1e-6
	clip := p.clip
	w := intrinsics.simd_shuffle(clip, clip, 3, 3, 3, 3)
	below, above := signs(clip + w - Four{0, 0, 0, EPSILON}), signs(w - clip)
	p.outside = u16(below) | u16(above & 7) << 4
	if p.outside != 0 {
		if guard := w * splat(GUARD); (signs(clip + guard) | signs(guard - clip)) & 3 != 0 {
			p.outside |= BEYOND_GUARD
		}
		if p.outside & NO_W != 0 {
			return
		}
	}
	p.by_w = 1 / intrinsics.simd_extract(clip, 3)
	at := cast(Lane)(clip * splat(p.by_w) * s.view_scale + s.view_move)
	p.x = intrinsics.simd_extract(at, 0) - PLACE_UP
	p.y = intrinsics.simd_extract(at, 1) - PLACE_UP
	p.z = intrinsics.simd_extract(at, 2)
}

// Which of the four are below 0
@(private)
signs :: #force_inline proc "contextless" (v: Four) -> u8 {
	return transmute(u8)intrinsics.simd_extract_msbs(transmute(Lane)v)
}

// All else that is known of a vertex, once a triangle needs it
@(private)
point_finish :: proc "contextless" (s: ^Soft, index: u32) -> ^Point {
	p := &s.points[index]
	if p.state & FINISHED != 0 {
		return p
	}
	p.state |= FINISHED
	v := &s.vertices[index]
	world := point_transform(&s.placed, v.position)
	normal := direction_transform(&s.turned, v.normal)
	x, y: f32
	if s.texture != nil {
		x, y = v.uv.x * f32(s.texture.width) * 65536, v.uv.y * f32(s.texture.height) * 65536
	}
	p.world = intrinsics.simd_replace(world, 3, x)
	p.normal = normal
	p.tint = ONES
	if s.tinted {
		p.tint = Four{f32(v.color.r), f32(v.color.g), f32(v.color.b), f32(v.color.a)} * splat(1.0 / 255)
	}
	if s.shadows != nil {
		p.shadow = point_transform(&s.sunned, xyz(world) + unit(xyz(normal)) * s.sun_lift)
	}
	p.shadow = intrinsics.simd_replace(p.shadow, 3, y)
	point_places(s, p)
	return p
}

// Where it is in the texture and in the picture of the sun, as whole numbers
@(private)
point_places :: proc "contextless" (s: ^Soft, p: ^Point) {
	if s.texture != nil {
		u, v := texture_place(s, intrinsics.simd_extract(p.world, 3), intrinsics.simd_extract(p.shadow, 3))
		p.lit[6], p.lit[7] = truncate(u), truncate(v)
	}
	if s.shadows != nil {
		p.past_sun = shadow_sides(s, p.shadow)
		at := transmute([4]i32)shadow_limit(s, p.shadow)
		p.dark[6], p.dark[7], p.depth = at.x, at.y, at.z
	}
}

@(private)
xyz :: #force_inline proc "contextless" (v: Four) -> Vec3 {
	return {intrinsics.simd_extract(v, 0), intrinsics.simd_extract(v, 1), intrinsics.simd_extract(v, 2)}
}

@(private)
point_light :: proc "contextless" (s: ^Soft, p: ^Point) {
	if p.state & LIT == 0 {
		p.state |= LIT
		shade: Shade
		light_find(s, xyz(p.world), xyz(p.normal), p.tint, &shade)
		light_store(&p.lit, shade.lit)
		light_store(&p.dark, shade.dark)
	}
}

// The first six of the values
@(private)
light_store :: #force_inline proc "contextless" (to: ^Values, from: Light) {
	light, glow := transmute([4]i32)cast(Lane)from[0], transmute([4]i32)cast(Lane)from[1]
	to[0], to[1], to[2] = light.x, light.y, light.z
	to[3], to[4], to[5] = glow.z, glow.x, glow.y
}

@(private)
light_fetch :: #force_inline proc "contextless" (from: ^Values) -> Light {
	return {cast(Four)Lane{from[0], from[1], from[2], 0}, cast(Four)Lane{from[4], from[5], from[3], 0}}
}

// -- Cutting --

@(private)
Clip_Plane :: enum u8 {
	W, // in front of the eye
	Near,
	Far,
	Left, // these four at GUARD
	Right,
	Bottom,
	Top,
}

// How far inside a point is
@(private)
clip_distance :: #force_inline proc "contextless" (p: Four, plane: Clip_Plane) -> f32 {
	x, y, z, w := intrinsics.simd_extract(p, 0), intrinsics.simd_extract(p, 1), intrinsics.simd_extract(p, 2), intrinsics.simd_extract(p, 3)
	switch plane {
	case .W:      return w - 1e-5
	case .Near:   return w + z
	case .Far:    return w - z
	case .Left:   return GUARD * w + x
	case .Right:  return GUARD * w - x
	case .Bottom: return GUARD * w + y
	case .Top:    return GUARD * w - y
	}
	return 0
}

/*
Sutherland and Hodgman's algorithm: what is left inside of one plane goes to the next. It works on x, y, z and w before
anything is divided, so that nothing behind the camera ever is. An edge is always cut from its inner end, and two triangles
that share it get the same point.
*/
@(private)
triangle_clip :: proc "contextless" (c: ^Context, corners: [3]u32) {
	s := c.soft
	if s.point_count + 2 * len(Clip_Plane) > len(s.points) {
		batch_flush(c)
		s.point_count = VERTICES_MOST // nothing points to those any more
	}
	lists: [2][CORNERS_MOST]u32
	count := 3
	for corner, i in corners {
		if s.colors {
			point_finish(s, corner)
		}
		lists[0][i] = corner
	}
	now := 0
	for plane in Clip_Plane {
		from, to := &lists[now], &lists[1 - now]
		kept, cut := 0, false
		before := from[count - 1]
		d_before := clip_distance(s.points[before].clip, plane)
		for i in 0 ..< count {
			corner := from[i]
			d := clip_distance(s.points[corner].clip, plane)
			if (d >= 0) != (d_before >= 0) {
				cut = true
				if d >= 0 {
					to[kept] = point_between(s, corner, before, d / (d - d_before))
				} else {
					to[kept] = point_between(s, before, corner, d_before / (d_before - d))
				}
				kept += 1
			}
			if d >= 0 {
				to[kept] = corner
				kept += 1
			} else {
				cut = true
			}
			before, d_before = corner, d
		}
		if kept < 3 {
			return
		}
		if cut {
			now, count = 1 - now, kept
		}
	}
	list := &lists[now]
	for i in 1 ..< count - 1 {
		triangle_add(c, list[0], list[i], list[i + 1])
	}
}

@(private)
point_between :: proc "contextless" (s: ^Soft, a, b: u32, t: f32) -> u32 {
	index := s.point_count
	s.point_count += 1
	from, to, p := &s.points[a], &s.points[b], &s.points[index]
	part := splat(t)
	p.clip = from.clip + (to.clip - from.clip) * part
	p.state = 0
	if s.colors {
		p.state = FINISHED
		p.world = from.world + (to.world - from.world) * part
		p.normal = from.normal + (to.normal - from.normal) * part
		p.tint = from.tint + (to.tint - from.tint) * part
		p.shadow = from.shadow + (to.shadow - from.shadow) * part
		point_places(s, p)
	}
	point_project(s, p)
	p.z = clamp(p.z, 0, DEPTH_FAR)
	return u32(index)
}

// -- Triangles on the screen --

@(private)
triangle_add :: #force_inline proc "contextless" (c: ^Context, a, b, e: u32) {
	s := c.soft
	b, e := b, e
	p0, p1, p2 := &s.points[a], &s.points[b], &s.points[e]
	area := i64(p1.x - p0.x) * i64(p2.y - p0.y) - i64(p1.y - p0.y) * i64(p2.x - p0.x)
	if area == 0 {
		return
	}
	if area < 0 { // counterclockwise, as y goes down here
		if s.pipeline.cull == .Front {
			return
		}
		b, e = e, b
		p1, p2 = p2, p1
		area = -area
	} else if s.pipeline.cull == .Back {
		return
	}
	if s.pipeline.wireframe && s.colors {
		triangle_outline(c, a, b, e)
		return
	}
	// Pixels whose middle, at 8 subpixels, lies in the box around it
	x0 := max((min(p0.x, p1.x, p2.x) + 7) >> 4, 0)
	y0 := max((min(p0.y, p1.y, p2.y) + 7) >> 4, 0)
	x1 := min((max(p0.x, p1.x, p2.x) - 8) >> 4, i32(s.target.width) - 1)
	y1 := min((max(p0.y, p1.y, p2.y) - 8) >> 4, i32(s.target.height) - 1)
	if x0 > x1 || y0 > y1 {
		return
	}
	left, top := int(x0) / TILE, int(y0) / TILE
	right, bottom := int(x1) / TILE, int(y1) / TILE
	nodes := (right - left + 1) * (bottom - top + 1)
	if s.triangle_count == BATCH_MOST || s.node_count + nodes > NODES_MOST {
		batch_flush(c)
	}
	number := s.triangle_count
	s.triangle_count += 1
	if s.colors {
		c.stats.triangles_drawn += 1
	}
	t := &s.triangles[number]
	t.points = {a, b, e}
	t.area = area
	t.x0, t.y0, t.x1, t.y1 = x0, y0, x1, y1
	t.z_least = min(p0.z, p1.z, p2.z)
	edge_set(t, 0, p1, p2)
	edge_set(t, 1, p2, p0)
	edge_set(t, 2, p0, p1)
	t.is_even = x1 - x0 < s.even_most && y1 - y0 < s.even_most
	if s.colors && t.is_even {
		// Across so few pixels nobody sees that u and v should not go evenly, unless it reaches far into the picture.
		t.is_even = max(p0.by_w, p1.by_w, p2.by_w) < 1.2 * min(p0.by_w, p1.by_w, p2.by_w)
	}
	for row in top ..= bottom {
		for column in left ..= right {
			tile := row * s.tile_columns + column
			s.nodes[s.node_count].triangle = u32(number)
			s.nodes[s.node_count].next = 0
			s.node_count += 1
			if s.last[tile] == 0 {
				s.first[tile] = u32(s.node_count)
			} else {
				s.nodes[s.last[tile] - 1].next = u32(s.node_count)
			}
			s.last[tile] = u32(s.node_count)
		}
	}
	s.tiles_low = {min(s.tiles_low.x, left), min(s.tiles_low.y, top)}
	s.tiles_high = {max(s.tiles_high.x, right), max(s.tiles_high.y, bottom)}
}

@(private)
SMALL :: 14 // our choice, pixels: up to here light goes evenly from vertex to vertex
@(private)
MEDIUM :: 48 // our choice, pixels: the same if nothing on it shines

/*
Pineda's edge function: at a place p it is (b - a) x (p - a), which is above 0 on the inner side. It is a sum, so one step
to the side adds the same everywhere. If it is 0 the middle of the pixel lies on the edge, and it belongs to the triangle
if that is a top or a left one, so that of two triangles with one edge exactly one has it. That is done by taking 1 away
from the others.
https://learn.microsoft.com/en-us/windows/win32/direct3d11/d3d10-graphics-programming-guide-rasterizer-stage-rules
https://fgiesen.wordpress.com/2011/07/06/a-trip-through-the-graphics-pipeline-2011-part-6/
*/
@(private)
edge_set :: #force_inline proc "contextless" (t: ^Triangle, i: int, a, b: ^Point) {
	x, y := a.y - b.y, b.x - a.x
	t.edge_x[i], t.edge_y[i] = x, y
	t.edge[i] = -(i64(x) * i64(a.x) + i64(y) * i64(a.y))
	if !(x > 0 || x == 0 && y > 0) {
		t.edge[i] -= 1
	}
}

@(private)
batch_clear :: proc "contextless" (s: ^Soft) {
	s.triangle_count, s.node_count = 0, 0
	s.tiles_low, s.tiles_high = max(int), -1
}

// Draws what is in the bins, and empties them.
@(private)
batch_flush :: proc "contextless" (c: ^Context) {
	s := c.soft
	if s.triangle_count == 0 {
		return
	}
	began := clock_read(c)
	for row in s.tiles_low.y ..= s.tiles_high.y {
		for column in s.tiles_low.x ..= s.tiles_high.x {
			tile := row * s.tile_columns + column
			for node := s.first[tile]; node != 0; node = s.nodes[node - 1].next {
				triangle_draw(c, &s.triangles[s.nodes[node - 1].triangle], i32(column * TILE), i32(row * TILE))
			}
			s.first[tile], s.last[tile] = 0, 0
		}
	}
	batch_clear(s)
	s.flushed_us += clock_read(c) - began
}
