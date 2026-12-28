package gpu

import "base:intrinsics"

/*
From triangles to pixels, one tile of 64 by 64 at a time. In it a large triangle goes block by block, 8 by 8: one that lies
outside of an edge, or behind all that its pixels show already, costs a few additions, and one that lies inside of all three
is filled without looking at edges again. What u, v and the light are is worked out where four blocks meet, with a division
for the perspective, and goes evenly in between. On what is dull light is only worked out at every other of those corners.

A triangle that is not large is even: all of it goes from vertex to vertex, in whole numbers from there on. See SMALL. A
small one is a single patch, and one of up to MEDIUM is still drawn by the block, but needs none of those corners.

In the loop over pixels there are only whole numbers, and in as few additions as possible: two that grow go into one of 64
bits, (a << 32) + b. The sum of two of those is right in both halves, and so is a multiple, as long as b is not below 0
where it is read. See LIGHT_LEAST.

Edges are 64 bits wide in a picture, and 32 in a tile that they go through. There a pixel is at most 64 pixels, or 2^10
subpixels, from the edge to each side. With points within 2^14 pixels, or 2^18 subpixels, that is below 2^10 * 2^19.
*/

@(private)
Lane :: #simd[4]i32

@(private)
Corner :: struct {
	lit:      [2]Lane, // light: red, green, blue, u; glow: red, green, blue, v
	dark:     [2]Lane, // the same in the shadow, with x and y in the picture of the sun
	depth:    i32, // from the sun
	past_sun: u8, // as of a Point
}

@(private)
SIDE_CORNERS :: TILE / BLOCK + 1

// Those of one triangle in one tile
@(private)
Corners :: struct {
	list:   [SIDE_CORNERS * SIDE_CORNERS]Corner,
	made:   [SIDE_CORNERS * SIDE_CORNERS]u32, // equal to `turn`: it is there
	turn:   u32,
	x0, y0: i32,
	points: [3]^Point,
	// The share that each vertex has of a pixel, before the perspective, at the middle of the first and for each step
	start, step_x, step_y: Four,
	by_w:   Four, // of the vertices
	least:  f32, // of those, by 4
	normal: Vec3, // for Flat
}

// Something to fill: all that the loops over pixels need
@(private)
Patch :: struct {
	x, y, w, h:             i32,
	edge, edge_x, edge_y:   [3]i32, // at the first pixel, and for a step
	z, z_x, z_y:            i32,
	value, by_x, by_y, by_xy: [8]i64, // LR LG, LB GB, GR GG, U V; the same three in the dark; X Y in the picture of the sun
	depth, depth_x, depth_y, depth_xy: i32, // from the sun
	level:                  ^Level,
	alpha:                  u32, // of 256
}

@(private)
U_V :: 3
@(private)
DARK :: 4
@(private)
SUN :: 7

@(private)
Sunlight :: enum u8 {
	Lit,
	Dark,
	Both, // each pixel has to look
}

@(private)
Sampling :: enum u8 {
	None,
	Nearest,
	Smooth,
}

@(private)
pair :: #force_inline proc "contextless" (a, b: i32) -> i64 {
	return i64(a) << 32 + i64(b)
}

@(private)
target_clear :: proc "contextless" (t: ^Target_Slot, pass: Begin_Pass) {
	count := t.width * t.height
	if t.color != nil {
		if len(pass.clear_rows) >= t.height {
			for y in 0 ..< t.height {
				words_fill(raw_data(t.color[y * t.width:]), t.width, pass.clear_rows[y])
			}
		} else {
			words_fill(raw_data(t.color), count, pass.clear_color)
		}
	}
	far := i32(clamp01(pass.clear_depth) * DEPTH_FAR)
	words_fill(([^]u32)(raw_data(t.depth)), count, u32(far))
	for &depth in t.far {
		depth = far
	}
}

@(private)
words_fill :: proc "contextless" (to: [^]u32, count: int, word: u32) {
	Eight :: #simd[4]u32
	many := Eight{word, word, word, word}
	i := 0
	for ; i + 16 <= count; i += 16 {
		intrinsics.unaligned_store((^Eight)(to[i:]), many)
		intrinsics.unaligned_store((^Eight)(to[i + 4:]), many)
		intrinsics.unaligned_store((^Eight)(to[i + 8:]), many)
		intrinsics.unaligned_store((^Eight)(to[i + 12:]), many)
	}
	for ; i < count; i += 1 {
		to[i] = word
	}
}

// The nearest and farthest depth in each block of a picture of the sun, so that most blocks on the screen need not look at
// its pixels.
@(private)
target_measure :: proc "contextless" (t: ^Target_Slot) {
	for row in 0 ..< (t.height + BLOCK - 1) / BLOCK {
		for column in 0 ..< t.block_columns {
			near, far := i32(max(i32)), i32(0)
			left := column * BLOCK
			for y in row * BLOCK ..< min((row + 1) * BLOCK, t.height) {
				for depth in t.depth[y * t.width + left:][:min(BLOCK, t.width - left)] {
					near, far = min(near, depth), max(far, depth)
				}
			}
			t.near[row * t.block_columns + column] = near
			t.far[row * t.block_columns + column] = far
		}
	}
}

// Draws what is in one tile.
@(private)
triangle_draw :: proc "contextless" (c: ^Context, t: ^Triangle, tile_x, tile_y: i32) {
	s := c.soft
	x0, y0 := max(t.x0, tile_x), max(t.y0, tile_y)
	x1, y1 := min(t.x1, tile_x + TILE - 1), min(t.y1, tile_y + TILE - 1)
	is_small := t.is_even && t.x1 - t.x0 < SMALL && t.y1 - t.y0 < SMALL // one patch is enough
	if is_small && s.colors && !s.pipeline.no_depth_test {
		// Behind something as a whole?
		hidden := true
		for by := y0 / BLOCK; by <= y1 / BLOCK && hidden; by += 1 {
			for bx := x0 / BLOCK; bx <= x1 / BLOCK; bx += 1 {
				if t.z_least < s.target.far[int(by) * s.target.block_columns + int(bx)] {
					hidden = false
					break
				}
			}
		}
		if hidden {
			c.stats.blocks_hidden += 1
			return
		}
	}
	p0, p1, p2 := &s.points[t.points[0]], &s.points[t.points[1]], &s.points[t.points[2]]
	if s.colors && !is_small && t.is_even && s.shadows != nil {
		// Where the picture of the sun ends the place in it stops, and does not go evenly any more.
		a, b, e := point_finish(s, t.points[0]).past_sun, point_finish(s, t.points[1]).past_sun, point_finish(s, t.points[2]).past_sun
		t.is_even = a | b | e == 0 || a & b & e != 0
	}
	is_single := is_small || !s.colors && x1 - x0 < 2 * SMALL && y1 - y0 < 2 * SMALL

	// Everything is counted from the first pixel of the patch, or of the first block.
	q: Patch
	bx0, by0 := x0, y0
	if !is_single {
		bx0, by0 = x0 &~ (BLOCK - 1), y0 &~ (BLOCK - 1)
	}
	tile_edge: [3]i32 // one that all of the tile is inside of does not matter here
	inside := 0
	for i in 0 ..< 3 {
		step_x, step_y := i64(t.edge_x[i]) * SUBPIXELS, i64(t.edge_y[i]) * SUBPIXELS
		e := t.edge[i] + i64(t.edge_x[i]) * i64(bx0 * SUBPIXELS + 8) + i64(t.edge_y[i]) * i64(by0 * SUBPIXELS + 8)
		wide, high := i64(x1 - bx0), i64(y1 - by0)
		if e + max(step_x * wide, 0) + max(step_y * high, 0) < 0 {
			return
		}
		if e + min(step_x * wide, 0) + min(step_y * high, 0) >= 0 {
			inside += 1
			continue // all three stay 0, which is inside
		}
		tile_edge[i], q.edge_x[i], q.edge_y[i] = i32(e), i32(step_x), i32(step_y)
	}

	// Depth goes evenly over the screen.
	tile_z: i32
	shares: Shares
	if t.is_even {
		shares = shares_find(t, bx0, by0)
		z_x, z_y := plane(p0.z, p1.z, p2.z, shares.step_x), plane(p0.z, p1.z, p2.z, shares.step_y)
		z := i64(p2.z) + plane(p0.z, p1.z, p2.z, shares.start)
		if s.bias_slope | s.bias != 0 {
			z += (abs(z_x) + abs(z_y)) * s.bias_slope >> 8 + s.bias
		}
		q.z_x, q.z_y, tile_z = i32(z_x), i32(z_y), i32(z)
	} else {
		by_area := 1 / f64(t.area)
		z0, z1, z2 := f64(p0.z), f64(p1.z), f64(p2.z)
		z_x := (z0 * f64(t.edge_x[0]) + z1 * f64(t.edge_x[1]) + z2 * f64(t.edge_x[2])) * by_area * SUBPIXELS
		z_y := (z0 * f64(t.edge_y[0]) + z1 * f64(t.edge_y[1]) + z2 * f64(t.edge_y[2])) * by_area * SUBPIXELS
		z: f64
		if t.area < THIN { // the slope of something so thin says nothing
			z, z_x, z_y = (z0 + z1 + z2) / 3, 0, 0
		} else {
			z = z0 + z_x * (f64(bx0) + 0.5 - f64(p0.x) / SUBPIXELS) + z_y * (f64(by0) + 0.5 - f64(p0.y) / SUBPIXELS)
		}
		z += (abs(z_x) + abs(z_y)) * f64(s.pipeline.depth_bias) + f64(s.bias)
		q.z_x, q.z_y, tile_z = i32(truncate_f64(z_x)), i32(truncate_f64(z_y)), i32(truncate_f64(z))
	}

	if is_single {
		q.x, q.y, q.w, q.h = x0, y0, x1 - x0 + 1, y1 - y0 + 1
		q.edge, q.z = tile_edge, tile_z
		if s.colors {
			sunlight := patch_from_points(s, t, &q, &shares, p0, p1, p2)
			patch_draw(c, &q, sunlight, inside == 3)
		} else {
			patch_depth(s, &q, inside == 3)
		}
		return
	}

	even: Patch // what an even one has at the first pixel
	sunlight: Sunlight
	if s.colors {
		if t.is_even {
			sunlight = patch_from_points(s, t, &even, &shares, p0, p1, p2)
		} else {
			corners_begin(s, t, bx0, by0, p0, p1, p2)
		}
	}
	for by := by0; by <= y1; by += BLOCK {
		row_edge, row_z := tile_edge, tile_z
		tile_edge += q.edge_y * BLOCK
		tile_z += q.z_y * BLOCK
		for bx := bx0; bx <= x1; bx += BLOCK {
			edge, z := row_edge, row_z
			row_edge += q.edge_x * BLOCK
			row_z += q.z_x * BLOCK
			full := true
			if inside < 3 {
				out := false
				for e, i in edge {
					step_x, step_y := q.edge_x[i] * (BLOCK - 1), q.edge_y[i] * (BLOCK - 1)
					out |= e + max(step_x, 0) + max(step_y, 0) < 0
					full &&= e + min(step_x, 0) + min(step_y, 0) >= 0
				}
				if out {
					continue
				}
			}
			block := int(by) / BLOCK * s.target.block_columns + int(bx) / BLOCK
			if !s.pipeline.no_depth_test && t.z_least >= s.target.far[block] {
				c.stats.blocks_hidden += 1
				continue
			}
			q.x, q.y, q.w, q.h = bx, by, min(BLOCK, x1 - bx + 1), min(BLOCK, y1 - by + 1)
			q.edge, q.z = edge, z
			if full {
				// The four corners tell how far away any of it is.
				far := i64(z) + max(i64(q.z_x) * (BLOCK - 1), 0) + max(i64(q.z_y) * (BLOCK - 1), 0)
				near := i64(z) + min(i64(q.z_x) * (BLOCK - 1), 0) + min(i64(q.z_y) * (BLOCK - 1), 0)
				if !s.pipeline.no_depth_test && near >= i64(s.target.far[block]) {
					c.stats.blocks_hidden += 1
					continue
				}
				whole := bx + BLOCK <= x1 + 1 || x1 == i32(s.target.width) - 1
				whole &&= by + BLOCK <= y1 + 1 || y1 == i32(s.target.height) - 1
				if whole && s.writes_depth {
					s.target.far[block] = min(s.target.far[block], i32(min(far, DEPTH_FAR)))
				}
			}
			if !s.colors {
				patch_depth(s, &q, full)
				continue
			}
			here := sunlight
			if !t.is_even {
				here = patch_from_corners(s, &q, int(bx - bx0) / BLOCK, int(by - by0) / BLOCK)
			} else {
				patch_move(&q, &even, bx - bx0, by - by0, sunlight == .Both)
				if sunlight == .Both {
					here = patch_sunlight(s, &q)
					if here == .Dark { // then only the first pairs are looked at
						for i in 0 ..< U_V {
							q.value[i], q.by_x[i], q.by_y[i] = q.value[DARK + i], q.by_x[DARK + i], q.by_y[DARK + i]
						}
					}
				}
			}
			patch_draw(c, &q, here, full)
		}
	}
}

@(private)
THIN :: 2 * SUBPIXELS * SUBPIXELS * 2 // our choice: triangles of less than two pixels are of one color

// The lower 32 bits are right even where the number does not fit in them, and what goes around comes around.
@(private)
truncate_f64 :: #force_inline proc "contextless" (x: f64) -> i64 {
	return i64(x) if abs(x) < 1 << 62 else 0
}

@(private)
truncate :: #force_inline proc "contextless" (x: f32) -> i32 {
	return i32(i64(x)) if abs(x) < 1 << 62 else 0
}

// -- Light, and places in textures: a patch between corners --

@(private)
corners_begin :: proc "contextless" (s: ^Soft, t: ^Triangle, x0, y0: i32, p0, p1, p2: ^Point) {
	k := &s.corners
	k.turn += 1
	k.x0, k.y0 = x0, y0
	k.points = {p0, p1, p2}
	by_area := 1 / f64(t.area)
	starts, steps_x, steps_y: [4]f32
	for i in 0 ..< 3 {
		e := t.edge[i] + i64(t.edge_x[i]) * i64(x0 * SUBPIXELS + 8) + i64(t.edge_y[i]) * i64(y0 * SUBPIXELS + 8)
		starts[i] = f32(f64(e) * by_area)
		steps_x[i] = f32(f64(t.edge_x[i]) * by_area * (SUBPIXELS * BLOCK))
		steps_y[i] = f32(f64(t.edge_y[i]) * by_area * (SUBPIXELS * BLOCK))
	}
	k.start = transmute(Four)starts
	k.step_x = transmute(Four)steps_x
	k.step_y = transmute(Four)steps_y
	k.by_w = {p0.by_w, p1.by_w, p2.by_w, 0}
	k.least = min(p0.by_w, p1.by_w, p2.by_w) * 0.25
	for index in t.points {
		p := point_finish(s, index)
		if s.lights_points {
			point_light(s, p)
		}
	}
	if s.pipeline.shading == .Flat {
		k.normal = face_normal(s, p0, p1, p2)
	}
}

// Of a triangle as it is seen
@(private)
face_normal :: proc "contextless" (s: ^Soft, p0, p1, p2: ^Point) -> Vec3 {
	a, b, e := xyz(p0.world), xyz(p1.world), xyz(p2.world)
	u, v := b - a, e - a
	n := unit({u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x})
	return n if dot3(n, s.frame.eye - a) >= 0 else -n
}

@(private)
corner_find :: #force_inline proc "contextless" (s: ^Soft, column, row: int) -> ^Corner {
	k := &s.corners
	number := row * SIDE_CORNERS + column
	if k.made[number] != k.turn {
		k.made[number] = k.turn
		corner_make(s, &k.list[number], column, row)
	}
	return &k.list[number]
}

@(private)
corner_make :: proc "contextless" (s: ^Soft, to: ^Corner, column, row: int) {
	k := &s.corners
	shares := (k.start + k.step_x * splat(f32(column)) + k.step_y * splat(f32(row))) * k.by_w
	// Beyond the triangle a corner can lie behind the horizon, where this goes through 0.
	sum := max(sum3(shares), k.least)
	shares *= splat(1 / sum)
	a := intrinsics.simd_shuffle(shares, shares, 0, 0, 0, 0)
	b := intrinsics.simd_shuffle(shares, shares, 1, 1, 1, 1)
	e := intrinsics.simd_shuffle(shares, shares, 2, 2, 2, 2)
	p0, p1, p2 := k.points[0], k.points[1], k.points[2]
	world := p0.world * a + p1.world * b + p2.world * e
	sun := p0.shadow * a + p1.shadow * b + p2.shadow * e
	u, v: i32
	if s.texture != nil {
		x, y := texture_place(s, intrinsics.simd_extract(world, 3), intrinsics.simd_extract(sun, 3))
		u, v = truncate(x), truncate(y)
	}
	lit, dark: [2]Lane
	if s.is_dull && (column | row) & 1 != 0 {
		// Light changes slowly on what does not shine, so that every other corner is enough.
		left, right, top, low := column &~ 1, column + column & 1, row &~ 1, row + row & 1
		one, other := corner_find(s, left, top), corner_find(s, right, low)
		HALF :: #simd[4]u32{1, 1, 1, 1}
		for i in 0 ..< 2 {
			lit[i] = intrinsics.simd_shr(one.lit[i] + other.lit[i], HALF)
			dark[i] = intrinsics.simd_shr(one.dark[i] + other.dark[i], HALF)
		}
	} else {
		shade: Shade
		corner_light(s, &shade, world, {a, b, e})
		for i in 0 ..< 2 {
			lit[i], dark[i] = cast(Lane)shade.lit[i], cast(Lane)shade.dark[i]
		}
	}
	to.lit = {intrinsics.simd_replace(lit[0], 3, u), intrinsics.simd_replace(lit[1], 3, v)}
	if s.shadows != nil {
		to.past_sun = shadow_sides(s, sun)
		at := shadow_limit(s, sun)
		to.dark = {
			intrinsics.simd_replace(dark[0], 3, intrinsics.simd_extract(at, 0)),
			intrinsics.simd_replace(dark[1], 3, intrinsics.simd_extract(at, 1)),
		}
		to.depth = intrinsics.simd_extract(at, 2)
	}
}

// `shares` is what each vertex has of the place.
@(private)
corner_light :: proc "contextless" (s: ^Soft, to: ^Shade, world: Four, shares: [3]Four) {
	k := &s.corners
	p0, p1, p2 := k.points[0], k.points[1], k.points[2]
	a, b, e := shares[0], shares[1], shares[2]
	normal := k.normal if s.pipeline.shading == .Flat else xyz(p0.normal * a + p1.normal * b + p2.normal * e)
	tint := ONES
	if s.lights_points || s.tinted {
		// A color must not go below 0, so what is beyond the triangle gets that of its edge.
		a, b, e = intrinsics.simd_max(a, ZEROS), intrinsics.simd_max(b, ZEROS), intrinsics.simd_max(e, ZEROS)
		by_sum := ONES / (a + b + e)
		a, b, e = a * by_sum, b * by_sum, e * by_sum
		if s.lights_points {
			lit := [3]Light{light_fetch(&p0.lit), light_fetch(&p1.lit), light_fetch(&p2.lit)}
			dark := [3]Light{light_fetch(&p0.dark), light_fetch(&p1.dark), light_fetch(&p2.dark)}
			for i in 0 ..< 2 {
				to.lit[i] = lit[0][i] * a + lit[1][i] * b + lit[2][i] * e
				to.dark[i] = dark[0][i] * a + dark[1][i] * b + dark[2][i] * e
			}
			return
		}
		tint = p0.tint * a + p1.tint * b + p2.tint * e
	}
	light_find(s, xyz(world), normal, tint, to)
}

// A place in the picture of the sun, moved to its border if it is outside: just before the middle of the last pixel, as
// each lookup also takes the pixels to the right and below.
@(private)
shadow_limit :: #force_inline proc "contextless" (s: ^Soft, at: Four) -> Lane {
	most := Four{f32(s.shadows.width - 1) * 65536 - 64, f32(s.shadows.height - 1) * 65536 - 64, DEPTH_FAR - 64, 0}
	return cast(Lane)intrinsics.simd_max(intrinsics.simd_min(at, most), ZEROS)
}

// The sides of that picture that a place is beyond, as bits
@(private)
shadow_sides :: #force_inline proc "contextless" (s: ^Soft, at: Four) -> u8 {
	most := Four{f32(s.shadows.width - 1) * 65536 - 64, f32(s.shadows.height - 1) * 65536 - 64, 0, 0}
	return signs(at) & 3 | (signs(most - at) & 3) << 2
}

// With Clamp it is only right up to the block that the border of a texture is in, as nothing looks at single pixels. It
// stops in the middle of the last texel, or Bilinear would mix in those of the other side.
@(private)
texture_place :: #force_inline proc "contextless" (s: ^Soft, u, v: f32) -> (f32, f32) {
	if s.texture.wrap == .Clamp {
		return clamp(u, 32768, f32(s.texture.width) * 65536 - 32768), clamp(v, 32768, f32(s.texture.height) * 65536 - 32768)
	}
	return u, v
}

@(private)
sum3 :: #force_inline proc "contextless" (v: Four) -> f32 {
	return intrinsics.simd_extract(v, 0) + intrinsics.simd_extract(v, 1) + intrinsics.simd_extract(v, 2)
}

// What the values are between four corners. The patch can be less than the block, but begins with it.
@(private)
patch_from_corners :: proc "contextless" (s: ^Soft, q: ^Patch, column, row: int) -> Sunlight {
	top_left, top_right := corner_find(s, column, row), corner_find(s, column + 1, row)
	low_left, low_right := corner_find(s, column, row + 1), corner_find(s, column + 1, row + 1)
	sunlight := Sunlight.Lit
	if s.shadows != nil && top_left.past_sun & top_right.past_sun & low_left.past_sun & low_right.past_sun == 0 {
		x := [4]i32{intrinsics.simd_extract(top_left.dark[0], 3), intrinsics.simd_extract(top_right.dark[0], 3), intrinsics.simd_extract(low_left.dark[0], 3), intrinsics.simd_extract(low_right.dark[0], 3)}
		y := [4]i32{intrinsics.simd_extract(top_left.dark[1], 3), intrinsics.simd_extract(top_right.dark[1], 3), intrinsics.simd_extract(low_left.dark[1], 3), intrinsics.simd_extract(low_right.dark[1], 3)}
		z := [4]i32{top_left.depth, top_right.depth, low_left.depth, low_right.depth}
		sunlight = shadow_ask(s,
			{min(x[0], x[1], x[2], x[3]), min(y[0], y[1], y[2], y[3]), min(z[0], z[1], z[2], z[3])},
			{max(x[0], x[1], x[2], x[3]), max(y[0], y[1], y[2], y[3]), max(z[0], z[1], z[2], z[3])},
		)
	}
	if sunlight == .Dark {
		lanes_spread(q, 0, top_left.dark, top_right.dark, low_left.dark, low_right.dark)
	} else {
		lanes_spread(q, 0, top_left.lit, top_right.lit, low_left.lit, low_right.lit)
	}
	if sunlight == .Both {
		lanes_spread(q, DARK, top_left.dark, top_right.dark, low_left.dark, low_right.dark)
		q.depth = top_left.depth
		q.depth_x, q.depth_y = (top_right.depth - top_left.depth) >> 3, (low_left.depth - top_left.depth) >> 3
		q.depth_xy = (low_right.depth - low_left.depth - top_right.depth + top_left.depth) >> 6
	}
	q.level = nil
	if s.texture != nil {
		u, v := intrinsics.simd_extract(top_left.lit[0], 3), intrinsics.simd_extract(top_left.lit[1], 3)
		u_x, v_x := (intrinsics.simd_extract(top_right.lit[0], 3) - u) >> 3, (intrinsics.simd_extract(top_right.lit[1], 3) - v) >> 3
		u_y, v_y := (intrinsics.simd_extract(low_left.lit[0], 3) - u) >> 3, (intrinsics.simd_extract(low_left.lit[1], 3) - v) >> 3
		u_xy := ((intrinsics.simd_extract(low_right.lit[0], 3) - intrinsics.simd_extract(low_left.lit[0], 3)) >> 3 - u_x) >> 3
		v_xy := ((intrinsics.simd_extract(low_right.lit[1], 3) - intrinsics.simd_extract(low_left.lit[1], 3)) >> 3 - v_x) >> 3
		texture_set(s, q, {u, v}, {u_x, v_x}, {u_y, v_y}, {u_xy, v_xy})
	}
	if s.pipeline.blend {
		k := &s.corners
		q.alpha = s.alpha * u32((intrinsics.simd_extract(k.points[0].tint, 3) + intrinsics.simd_extract(k.points[1].tint, 3) + intrinsics.simd_extract(k.points[2].tint, 3)) * 85.4) >> 8
	}
	return sunlight
}

@(private)
lanes_spread :: #force_inline proc "contextless" (q: ^Patch, at: int, a, b, c, d: [2]Lane) {
	BY_8 :: #simd[4]u32{3, 3, 3, 3}
	x0 := intrinsics.simd_shr(b[0] - a[0], BY_8)
	x1 := intrinsics.simd_shr(b[1] - a[1], BY_8)
	y0 := intrinsics.simd_shr(c[0] - a[0], BY_8)
	y1 := intrinsics.simd_shr(c[1] - a[1], BY_8)
	xy0 := intrinsics.simd_shr(intrinsics.simd_shr(d[0] - c[0], BY_8) - x0, BY_8)
	xy1 := intrinsics.simd_shr(intrinsics.simd_shr(d[1] - c[1], BY_8) - x1, BY_8)
	lanes_pair(&q.value, at, a[0], a[1])
	lanes_pair(&q.by_x, at, x0, x1)
	lanes_pair(&q.by_y, at, y0, y1)
	lanes_pair(&q.by_xy, at, xy0, xy1)
}

@(private)
lanes_pair :: #force_inline proc "contextless" (to: ^[8]i64, at: int, a, b: Lane) {
	x, y := transmute([4]i32)a, transmute([4]i32)b
	#no_bounds_check {
		to[at] = pair(x[0], x[1])
		to[at + 1] = pair(x[2], y[2])
		to[at + 2] = pair(y[0], y[1])
		to[at + 3] = pair(x[3], y[3]) // for the dark: SUN
	}
}

// Takes the copy of the texture in which one pixel goes about one texel further.
@(private)
texture_set :: #force_inline proc "contextless" (s: ^Soft, q: ^Patch, at, by_x, by_y, by_xy: [2]i32) {
	step := u32(max(abs(by_x.x), abs(by_x.y), abs(by_y.x), abs(by_y.y)))
	level := clamp(15 - int(intrinsics.count_leading_zeros(step + step >> 1 | 1)), 0, s.texture.level_count - 1)
	q.level = &s.texture.levels[level]
	s.sampling = .Smooth if s.texture.filter == .Bilinear && level == 0 else .Nearest
	n := uint(level)
	q.value[U_V] = pair(at.x >> n, at.y >> n)
	q.by_x[U_V] = pair(by_x.x >> n, by_x.y >> n)
	q.by_y[U_V] = pair(by_y.x >> n, by_y.y >> n)
	q.by_xy[U_V] = pair(by_xy.x >> n, by_xy.y >> n)
}

// Whether the sun reaches all of a box in its picture, or nothing of it
@(private)
shadow_ask :: proc "contextless" (s: ^Soft, low, high: [3]i32) -> Sunlight {
	sun := s.shadows
	left, top := min(int(low.x >> 16), sun.width - 1) / BLOCK, min(int(low.y >> 16), sun.height - 1) / BLOCK
	right := min(int(high.x >> 16) + 1, sun.width - 1) / BLOCK
	bottom := min(int(high.y >> 16) + 1, sun.height - 1) / BLOCK
	if (right - left + 1) * (bottom - top + 1) > 16 { // our choice: looking costs more than it saves
		return .Both
	}
	near, far := i32(max(i32)), i32(0)
	for row in top ..= bottom {
		for column in left ..= right {
			near = min(near, sun.near[row * sun.block_columns + column])
			far = max(far, sun.far[row * sun.block_columns + column])
		}
	}
	return .Lit if high.z <= near else .Dark if low.z > far else .Both
}

/*
-- A patch of an even triangle --

What such a triangle has goes evenly over the screen, so it is known everywhere from the first pixel and two steps. That
is found with whole numbers only, as there are thousands of such triangles in a picture.
*/

// How much the first two vertices have of a pixel, in SHARE_ONE. The third has the rest.
@(private)
Shares :: struct {
	start:          [2]i64, // of the pixel at x, y
	step_x, step_y: [2]i64,
}

@(private)
SHARE_BITS :: 24

/*
An even triangle is at most MEDIUM pixels wide and high, and has an area of THIN or more. So a step is below 2^14 * 2^34
before the bits go, an edge at a pixel around it below 2^22 * 2^34, and a step times a depth below 2^28 * 2^30. Only the
share of a pixel far beside a splinter can be so large that `plane` overflows. What it gives still has the right lower 32
bits, and as those are added up without looking at the rest, all is right again where the triangle is.
*/
@(private)
shares_find :: proc "contextless" (t: ^Triangle, x, y: i32) -> (shares: Shares) {
	if t.area < THIN { // the slope of something so thin says nothing
		shares.start = (1 << SHARE_BITS) / 3
		return
	}
	BITS :: 44
	by_area := (i64(1) << BITS) / t.area
	for i in 0 ..< 2 {
		e := t.edge[i] + i64(t.edge_x[i]) * i64(x * SUBPIXELS + 8) + i64(t.edge_y[i]) * i64(y * SUBPIXELS + 8)
		shares.start[i] = e * by_area >> (BITS - SHARE_BITS)
		shares.step_x[i] = i64(t.edge_x[i]) * SUBPIXELS * by_area >> (BITS - SHARE_BITS)
		shares.step_y[i] = i64(t.edge_y[i]) * SUBPIXELS * by_area >> (BITS - SHARE_BITS)
	}
	return
}
#assert(MEDIUM * SUBPIXELS * SUBPIXELS <= 1 << 14 && THIN >= 1 << 10)

// How much more than c it is with these shares
@(private)
plane :: #force_inline proc "contextless" (a, b, c: i32, shares: [2]i64) -> i64 {
	return (i64(a - c) * shares[0] + i64(b - c) * shares[1]) >> SHARE_BITS
}

// Pairs of values from `first` up to `end`, which go to `at` and behind it
@(private)
values_spread :: #force_inline proc "contextless" (q: ^Patch, at: int, a, b, c: ^Values, shares: ^Shares, first, end: int) {
	#no_bounds_check for i in first ..< end {
		a0, a1, b0, b1, c0, c1 := a[2 * i], a[2 * i + 1], b[2 * i], b[2 * i + 1], c[2 * i], c[2 * i + 1]
		q.value[at + i] = (i64(c0) + plane(a0, b0, c0, shares.start)) << 32 + i64(i32(i64(c1) + plane(a1, b1, c1, shares.start)))
		q.by_x[at + i] = plane(a0, b0, c0, shares.step_x) << 32 + plane(a1, b1, c1, shares.step_x)
		q.by_y[at + i] = plane(a0, b0, c0, shares.step_y) << 32 + plane(a1, b1, c1, shares.step_y)
	}
}

// All of an even triangle at the pixel that the shares begin at
@(private)
patch_from_points :: proc "contextless" (s: ^Soft, t: ^Triangle, q: ^Patch, shares: ^Shares, p0, p1, p2: ^Point) -> Sunlight {
	for index in t.points {
		point_finish(s, index)
	}
	lit, dark := [3]^Values{&p0.lit, &p1.lit, &p2.lit}, [3]^Values{&p0.dark, &p1.dark, &p2.dark}
	flat_lit, flat_dark: Values
	pairs := U_V // that have light in them
	if s.pipeline.shading == .Flat {
		third := splat(1.0 / 3)
		middle, tint := (p0.world + p1.world + p2.world) * third, (p0.tint + p1.tint + p2.tint) * third
		flat: Shade
		light_find(s, xyz(middle), face_normal(s, p0, p1, p2), tint, &flat)
		light_store(&flat_lit, flat.lit)
		light_store(&flat_dark, flat.dark)
		pairs = 0
	} else {
		point_light(s, p0)
		point_light(s, p1)
		point_light(s, p2)
	}
	sunlight := Sunlight.Lit
	if s.shadows != nil && p0.past_sun & p1.past_sun & p2.past_sun == 0 { // else nothing is known to be above it
		sunlight = shadow_ask(s,
			{min(dark[0][6], dark[1][6], dark[2][6]), min(dark[0][7], dark[1][7], dark[2][7]), min(p0.depth, p1.depth, p2.depth)},
			{max(dark[0][6], dark[1][6], dark[2][6]), max(dark[0][7], dark[1][7], dark[2][7]), max(p0.depth, p1.depth, p2.depth)},
		)
	}
	first := dark if sunlight == .Dark else lit
	values_spread(q, 0, first[0], first[1], first[2], shares, 0, pairs)
	if pairs == 0 {
		flat := &flat_dark if sunlight == .Dark else &flat_lit
		values_spread(q, 0, flat, flat, flat, shares, 0, U_V)
	}
	if sunlight == .Both {
		values_spread(q, DARK, dark[0], dark[1], dark[2], shares, 0, pairs)
		if pairs == 0 {
			values_spread(q, DARK, &flat_dark, &flat_dark, &flat_dark, shares, 0, U_V)
		}
		values_spread(q, DARK, dark[0], dark[1], dark[2], shares, U_V, U_V + 1)
		q.depth = p2.depth + i32(plane(p0.depth, p1.depth, p2.depth, shares.start))
		q.depth_x, q.depth_y = i32(plane(p0.depth, p1.depth, p2.depth, shares.step_x)), i32(plane(p0.depth, p1.depth, p2.depth, shares.step_y))
	}
	if s.texture != nil {
		at, by_x, by_y: [2]i32
		for &x, i in at {
			a, b, c := lit[0][6 + i], lit[1][6 + i], lit[2][6 + i]
			x = i32(i64(c) + plane(a, b, c, shares.start))
			by_x[i], by_y[i] = i32(plane(a, b, c, shares.step_x)), i32(plane(a, b, c, shares.step_y))
		}
		texture_set(s, q, at, by_x, by_y, 0)
	}
	if s.pipeline.blend {
		q.alpha = s.alpha * u32((intrinsics.simd_extract(p0.tint, 3) + intrinsics.simd_extract(p1.tint, 3) + intrinsics.simd_extract(p2.tint, 3)) * 85.4) >> 8
	}
	return sunlight
}

// What `from` has, x pixels to the right and y down
@(private)
patch_move :: #force_inline proc "contextless" (to, from: ^Patch, x, y: i32, shadows: bool) {
	#no_bounds_check for i in 0 ..< (8 if shadows else 4) {
		to.value[i] = from.value[i] + from.by_x[i] * i64(x) + from.by_y[i] * i64(y)
		to.by_x[i], to.by_y[i], to.by_xy[i] = from.by_x[i], from.by_y[i], 0
	}
	if shadows {
		to.depth = from.depth + from.depth_x * x + from.depth_y * y
		to.depth_x, to.depth_y, to.depth_xy = from.depth_x, from.depth_y, 0
	}
	to.level, to.alpha = from.level, from.alpha
}

// Whether the sun reaches a block of an even triangle
@(private)
patch_sunlight :: proc "contextless" (s: ^Soft, q: ^Patch) -> Sunlight {
	reach :: #force_inline proc "contextless" (at, by_x, by_y: i32) -> (low, high: i32) {
		x, y := i64(by_x) * (BLOCK - 1), i64(by_y) * (BLOCK - 1)
		return i32(clamp(i64(at) + min(x, 0) + min(y, 0), 0, DEPTH_FAR)), i32(clamp(i64(at) + max(x, 0) + max(y, 0), 0, DEPTH_FAR))
	}
	x0, x1 := reach(i32(q.value[SUN] >> 32), i32(q.by_x[SUN] >> 32), i32(q.by_y[SUN] >> 32))
	y0, y1 := reach(i32(q.value[SUN]), i32(q.by_x[SUN]), i32(q.by_y[SUN]))
	z0, z1 := reach(q.depth, q.depth_x, q.depth_y)
	return shadow_ask(s, {x0, y0, z0}, {x1, y1, z1})
}

// -- The loops over pixels --

@(private)
patch_draw :: #force_inline proc "contextless" (c: ^Context, q: ^Patch, sunlight: Sunlight, full: bool) {
	s := c.soft
	sampling := s.sampling if q.level != nil else .None
	shaded: int
	if s.mixes { // a color that is not simply put there. The shadow is that of the whole patch.
		switch sampling {
		case .None:    shaded = patch_mix(s, q, .None)
		case .Nearest: shaded = patch_mix(s, q, .Nearest)
		case .Smooth:  shaded = patch_mix(s, q, .Smooth)
		}
	} else if sunlight == .Both {
		switch sampling {
		case .None:    shaded = patch_fill(s, q, .None, true, true) if full else patch_fill(s, q, .None, true, false)
		case .Nearest: shaded = patch_fill(s, q, .Nearest, true, true) if full else patch_fill(s, q, .Nearest, true, false)
		case .Smooth:  shaded = patch_fill(s, q, .Smooth, true, true) if full else patch_fill(s, q, .Smooth, true, false)
		}
	} else {
		switch sampling {
		case .None:    shaded = patch_fill(s, q, .None, false, true) if full else patch_fill(s, q, .None, false, false)
		case .Nearest: shaded = patch_fill(s, q, .Nearest, false, true) if full else patch_fill(s, q, .Nearest, false, false)
		case .Smooth:  shaded = patch_fill(s, q, .Smooth, false, true) if full else patch_fill(s, q, .Smooth, false, false)
		}
	}
	c.stats.pixels_shaded += shaded
}

// The pixels of a row that are inside: from `first` up to `end`. A triangle has no gaps.
@(private)
row_span :: #force_inline proc "contextless" (q: ^Patch, edge: [3]i32) -> (first, end: i32) {
	e0, e1, e2 := edge[0], edge[1], edge[2]
	x0, x1, x2 := q.edge_x[0], q.edge_x[1], q.edge_x[2]
	for first < q.w && e0 | e1 | e2 < 0 {
		e0, e1, e2 = e0 + x0, e1 + x1, e2 + x2
		first += 1
	}
	end = first
	for end < q.w && e0 | e1 | e2 >= 0 {
		e0, e1, e2 = e0 + x0, e1 + x1, e2 + x2
		end += 1
	}
	return
}

// u and v are each 16.16, in one number.
@(private)
texel_find :: #force_inline proc "contextless" (level: Level, uv: i64, $SAMPLING: Sampling) -> u32 {
	when SAMPLING == .None {
		return max(u32)
	} else when SAMPLING == .Nearest {
		u, v := u32(uv >> 48), u32(uv) >> 16
		return level.texels[(v & (level.height - 1)) * level.width + u & (level.width - 1)]
	} else {
		at := uv - (0x8000 << 32 + 0x8000) // a texel is where its middle is
		u, v := u32(at >> 32), u32(at)
		x0, y0 := u >> 16 & (level.width - 1), (v >> 16 & (level.height - 1)) * level.width
		x1, y1 := (u >> 16 + 1) & (level.width - 1), ((v >> 16 + 1) & (level.height - 1)) * level.width
		across, down := u >> 8 & 255, v >> 8 & 255
		d := across * down >> 8
		b, c := across - d, down - d
		a := 256 - across - down + d
		t0, t1, t2, t3 := level.texels[y0 + x0], level.texels[y0 + x1], level.texels[y1 + x0], level.texels[y1 + x1]
		odd := (t0 & 0xFF00FF) * a + (t1 & 0xFF00FF) * b + (t2 & 0xFF00FF) * c + (t3 & 0xFF00FF) * d
		even := (t0 >> 8 & 0xFF00FF) * a + (t1 >> 8 & 0xFF00FF) * b + (t2 >> 8 & 0xFF00FF) * c + (t3 >> 8 & 0xFF00FF) * d
		return odd >> 8 & 0xFF00FF | even & 0xFF00FF00
	}
}

// texel * light + glow, for each of red, green and blue
@(private)
texel_light :: #force_inline proc "contextless" (texel: u32, v0, v1, v2: i64) -> u32 {
	r := (texel >> 16 & 255) * u32(v0 >> 32) + u32(v2 >> 32)
	g := (texel >> 8 & 255) * u32(v0) + u32(v2)
	b := (texel & 255) * u32(v1 >> 32) + u32(v1)
	return r & 0xFF0000 | g >> 8 & 0xFF00 | b >> 16
}

// a, with b over it by `share` of 256
@(private)
colors_mix :: #force_inline proc "contextless" (a, b, share: u32) -> u32 {
	odd := (a & 0xFF00FF) * (256 - share) + (b & 0xFF00FF) * share
	even := (a & 0xFF00) * (256 - share) + (b & 0xFF00) * share
	return odd >> 8 & 0xFF00FF | even >> 8 & 0xFF00
}

// How much of the sun gets there, of 256: four pixels of its picture are asked, and each counts by how close it is. This is
// percentage-closer filtering.
@(private)
shadow_find :: #force_inline proc "contextless" (sun: ^Target_Slot, at: i64, depth: i32) -> u32 {
	x, y := u32(at >> 32), u32(at)
	i := int(y >> 16) * sun.width + int(x >> 16)
	if i + sun.width + 1 >= len(sun.depth) || i < 0 {
		return 256
	}
	#no_bounds_check {
		a, b := sun.depth[i] >= depth, sun.depth[i + 1] >= depth
		c, d := sun.depth[i + sun.width] >= depth, sun.depth[i + sun.width + 1] >= depth
		sum := u32(a) + u32(b) + u32(c) + u32(d)
		if sum & 3 == 0 {
			return sum * 64
		}
		across, down := x >> 8 & 255, y >> 8 & 255
		top := (256 - across) * u32(a) + across * u32(b)
		low := (256 - across) * u32(c) + across * u32(d)
		return (top * (256 - down) + low * down) >> 8
	}
}

@(private)
patch_fill :: #force_no_inline proc "contextless" (s: ^Soft, q: ^Patch, $SAMPLING: Sampling, $SHADOWS, $FULL: bool) -> (shaded: int) {
	target := s.target
	level: Level // here, as the compiler does not know that what is written to is not that
	when SAMPLING != .None {
		level = q.level^
	}
	row_z := q.z
	row, by_x := q.value, q.by_x
	when !FULL {
		edge := q.edge
	}
	when SHADOWS {
		row_depth, depth_x := q.depth, q.depth_x
	}
	#no_bounds_check for y in q.y ..< q.y + q.h {
		first, end := i32(0), q.w
		when !FULL {
			first, end = row_span(q, edge)
		}
		if first < end {
			start := int(y) * target.width + int(q.x)
			colors, depths := raw_data(target.color)[start:], raw_data(target.depth)[start:]
			n := i64(first)
			z, z_x := row_z + first * q.z_x, q.z_x
			x0, x1, x2, x3 := by_x[0], by_x[1], by_x[2], by_x[3]
			v0, v1, v2, v3 := row[0] + n * x0, row[1] + n * x1, row[2] + n * x2, row[3] + n * x3
			when SHADOWS {
				d0, d1, d2, sun := row[4] + n * by_x[4], row[5] + n * by_x[5], row[6] + n * by_x[6], row[7] + n * by_x[7]
				depth := row_depth + first * depth_x
			}
			for x in first ..< end {
				if z < depths[x] {
					depths[x] = z
					texel := texel_find(level, v3, SAMPLING)
					when SHADOWS {
						share := shadow_find(s.shadows, sun, depth)
						color: u32
						if share == 256 {
							color = texel_light(texel, v0, v1, v2)
						} else if share == 0 {
							color = texel_light(texel, d0, d1, d2)
						} else {
							color = colors_mix(texel_light(texel, d0, d1, d2), texel_light(texel, v0, v1, v2), share)
						}
						colors[x] = color
					} else {
						colors[x] = texel_light(texel, v0, v1, v2)
					}
					shaded += 1
				}
				z += z_x
				v0 += x0
				v1 += x1
				v2 += x2
				when SAMPLING != .None {
					v3 += x3
				}
				when SHADOWS {
					d0 += by_x[4]
					d1 += by_x[5]
					d2 += by_x[6]
					sun += by_x[7]
					depth += depth_x
				}
			}
		}
		when !FULL {
			edge += q.edge_y
		}
		row_z += q.z_y
		COUNT :: 8 when SHADOWS else 4
		for i in 0 ..< COUNT {
			row[i] += q.by_y[i]
			by_x[i] += q.by_xy[i]
		}
		when SHADOWS {
			row_depth += q.depth_y
			depth_x += q.depth_xy
		}
	}
	return
}

// The same for what can be seen through, has holes, or does not care for depth.
@(private)
patch_mix :: #force_no_inline proc "contextless" (s: ^Soft, q: ^Patch, $SAMPLING: Sampling) -> (shaded: int) {
	target := s.target
	level: Level
	when SAMPLING != .None {
		level = q.level^
	}
	edge, row_z := q.edge, q.z
	row, by_x := q.value, q.by_x
	blends, tests, writes := s.pipeline.blend, !s.pipeline.no_depth_test, !s.pipeline.no_depth_write
	#no_bounds_check for y in q.y ..< q.y + q.h {
		first, end := row_span(q, edge)
		start := int(y) * target.width + int(q.x)
		colors, depths := raw_data(target.color)[start:], raw_data(target.depth)[start:]
		for x in first ..< end {
			n := i64(x)
			z := row_z + x * q.z_x
			if tests && z >= depths[x] {
				continue
			}
			texel := texel_find(level, row[3] + n * by_x[3], SAMPLING)
			if texel >> 24 < s.alpha_edge {
				continue
			}
			color := texel_light(texel, row[0] + n * by_x[0], row[1] + n * by_x[1], row[2] + n * by_x[2])
			if blends {
				alpha := q.alpha * (texel >> 24 + texel >> 31) >> 8
				color = colors_mix(colors[x], color, min(alpha, 256))
			}
			colors[x] = color
			if writes {
				depths[x] = z
			}
			shaded += 1
		}
		edge += q.edge_y
		row_z += q.z_y
		for i in 0 ..< 4 {
			row[i] += q.by_y[i]
			by_x[i] += q.by_xy[i]
		}
	}
	return
}

@(private)
patch_depth :: #force_no_inline proc "contextless" (s: ^Soft, q: ^Patch, full: bool) {
	target := s.target
	edge, row_z := q.edge, q.z
	#no_bounds_check for y in q.y ..< q.y + q.h {
		first, end := i32(0), q.w
		if !full {
			first, end = row_span(q, edge)
			edge += q.edge_y
		}
		depths := raw_data(target.depth)[int(y) * target.width + int(q.x):]
		z := row_z + first * q.z_x
		for x in first ..< end {
			if z < depths[x] {
				depths[x] = z
			}
			z += q.z_x
		}
		row_z += q.z_y
	}
}

// -- Wireframe --

@(private)
triangle_outline :: proc "contextless" (c: ^Context, a, b, e: u32) {
	s := c.soft
	points: [3]^Point
	for index, i in ([3]u32{a, b, e}) {
		points[i] = point_finish(s, index)
		point_light(s, points[i])
	}
	c.stats.triangles_drawn += 1
	line_draw(c, points[0], points[1])
	line_draw(c, points[1], points[2])
	line_draw(c, points[2], points[0])
}

// One pixel for each step along the longer side. Only the part in the picture is gone through: Liang and Barsky's way.
@(private)
line_draw :: proc "contextless" (c: ^Context, p, q: ^Point) {
	s := c.soft
	x, y := f32(p.x) / SUBPIXELS, f32(p.y) / SUBPIXELS
	x_by, y_by := f32(q.x) / SUBPIXELS - x, f32(q.y) / SUBPIXELS - y
	from, to := f32(0), f32(1)
	for side in ([4][2]f32{{-x_by, x}, {x_by, f32(s.target.width) - 0.01 - x}, {-y_by, y}, {y_by, f32(s.target.height) - 0.01 - y}}) {
		if side[0] == 0 {
			if side[1] < 0 {
				return
			}
		} else if t := side[1] / side[0]; side[0] < 0 {
			from = max(from, t)
		} else {
			to = min(to, t)
		}
	}
	if from > to {
		return
	}
	color_p, color_q := point_color(p), point_color(q)
	steps := int(max(abs(x_by), abs(y_by)) * (to - from)) + 1
	step := (to - from) / f32(steps)
	at_x, at_y := i32((x + x_by * from) * 65536), i32((y + y_by * from) * 65536)
	by_x, by_y := i32(x_by * step * 65536), i32(y_by * step * 65536)
	z, z_by := f32(p.z) + f32(q.z - p.z) * from, f32(q.z - p.z) * step
	at_z, by_z := i32(z) - DEPTH_FAR / 4096, i32(z_by)
	for i in 0 ..= steps {
		column, row := int(at_x >> 16), int(at_y >> 16)
		if column >= 0 && row >= 0 && column < s.target.width && row < s.target.height {
			pixel := row * s.target.width + column
			if at_z < s.target.depth[pixel] {
				s.target.color[pixel] = colors_mix(color_p, color_q, u32((from + f32(i) * step) * 256) & 511)
				c.stats.pixels_shaded += 1
			}
		}
		at_x, at_y, at_z = at_x + by_x, at_y + by_y, at_z + by_z
	}
}

@(private)
point_color :: proc "contextless" (p: ^Point) -> u32 {
	return texel_light(max(u32), pair(p.lit[0], p.lit[1]), pair(p.lit[2], p.lit[3]), pair(p.lit[4], p.lit[5]))
}
