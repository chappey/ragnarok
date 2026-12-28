package gift

import "base:intrinsics"
import "lib:math"

/*
Surfaces of one color each, which lib:draw/gpu would light at every corner of 8 by 8 pixels. Here a face gets its light once, and
its rows are filled four pixels at a time, which is ten times as fast in an emulator. The depths are those of lib:draw/gpu, so
both can draw into one picture.
*/

Face :: struct {
	points: [3]u16,
	normal: [3]i8, // of length 127
	color:  [3]u8, // in full light
	lit:    u32, // as it is on the screen, without fog
}

Facets :: struct {
	places:      []math.Vector3,
	faces:       []Face,
	place_count: int,
	face_count:  int,
	center:      math.Vector3,
	radius:      f32,
}

@(private="file")
Corner :: struct {
	x, y: i32, // in 256ths of a pixel
	away: i64, // in PLACES
	z:    i32,
}

@(private="file")
g_corners: [8192]Corner

facet_place :: proc "contextless" (f: ^Facets, p: math.Vector3) -> u16 {
	if f.place_count == len(f.places) {
		return 0
	}
	f.places[f.place_count] = p
	f.place_count += 1
	return u16(f.place_count - 1)
}

// Counterclockwise as it is seen from its front
facet_add :: proc "contextless" (f: ^Facets, a, b, c: u16, color: math.Vector3) {
	if f.face_count == len(f.faces) {
		return
	}
	p := f.places[a]
	n := math.normalize(math.cross(f.places[b] - p, f.places[c] - p))
	face := &f.faces[f.face_count]
	face.points = {a, b, c}
	for i in 0 ..< 3 {
		face.normal[i] = i8(n[i] * 127)
		face.color[i] = u8(clamp(color[i], 0, 1) * 255)
	}
	f.face_count += 1
}

facets_measure :: proc "contextless" (f: ^Facets) {
	low, high := math.Vector3(1e9), math.Vector3(-1e9)
	for p in f.places[:f.place_count] {
		low, high = math.min_each(low, p), math.max_each(high, p)
	}
	f.center, f.radius = (low + high) / 2, math.length(high - low) / 2
}

// What light makes of each face. The screen shows about the root of light, as in lib:draw/gpu.
facets_light :: proc "contextless" (f: ^Facets, w: ^Weather) {
	for &face in f.faces[:f.face_count] {
		n := math.Vector3{f32(face.normal.x), f32(face.normal.y), f32(face.normal.z)} / 127
		up := n.y * 0.5 + 0.5
		light := w.ground + (w.sky - w.ground) * up + w.sun * max(math.dot(n, w.to_sun), 0)
		if w.tree > 0.01 { // it shines from its middle, and all around
			p := f.places[face.points[0]]
			to := Vector3{0, 24, 0} - p
			away2 := math.dot(to, to)
			facing := max(math.dot(n, to) / math.sqrt(away2 + 0.01) + 0.25, 0)
			near := w.tree * facing * 1100 / (away2 + 500)
			light += Vector3{1.0, 0.62, 0.27} * (near / (1 + 0.4 * near)) // so that the snow below it is not only white
		}
		word: u32
		for i in 0 ..< 3 {
			word = word << 8 | u32(min(math.sqrt(max(light[i], 0) / (1 + light[i] * 0.35)) * f32(face.color[i]), 255))
		}
		face.lit = word
	}
}

// All of it, or only `some` of its faces
facets_draw :: proc "contextless" (v: ^View, f: ^Facets, w: ^Weather, some: []Face = nil) {
	if !view_sees(v, f.center, f.radius) {
		return
	}
	for p, i in f.places[:f.place_count] {
		x, y, z := i64(p.x * PLACES), i64(p.y * PLACES), i64(p.z * PLACES)
		c := &g_corners[i]
		c.away = (v.z[0] * x + v.z[1] * y + v.z[2] * z + v.z[3]) >> 14
		if c.away >= NEAREST {
			corner_place(v, c, (v.x[0] * x + v.x[1] * y + v.x[2] * z + v.x[3]) >> 14, (v.y[0] * x + v.y[1] * y + v.y[2] * z + v.y[3]) >> 14)
		}
	}
	right, bottom := i32(g_canvas.width) << 8, i32(g_canvas.height) << 8
	fog := word_of(math.lerp(w.horizon, w.middle, f32(0.35)))
	fog_by := i64(w.fog * 65536 * 1024 / PLACES)
	faces := some if some != nil else f.faces[:f.face_count]
	for &face in faces {
		a, b, c := &g_corners[face.points[0]], &g_corners[face.points[1]], &g_corners[face.points[2]]
		behind := int(a.away < NEAREST) + int(b.away < NEAREST) + int(c.away < NEAREST)
		if behind == 3 {
			continue
		}
		color := face.lit
		if fog_by > 0 { // as in lib:draw/gpu: x / (1 + x), of the square of the distance
			x := max((a.away + b.away + c.away) / 3, 0) * fog_by >> 16 // of 1024
			x = x * x >> 10
			color = colors_mix(color, fog, u32(x * 256 / (1024 + x)))
		}
		if behind > 0 {
			face_cut(v, f, &face, color)
			continue
		}
		if a.x < 0 && b.x < 0 && c.x < 0 || a.x > right && b.x > right && c.x > right || a.y < 0 && b.y < 0 && c.y < 0 || a.y > bottom && b.y > bottom && c.y > bottom {
			continue
		}
		face_fill(a, b, c, color)
	}
}

@(private="file")
NEAREST :: PLACES / 2

@(private="file")
corner_place :: #force_inline proc "contextless" (v: ^View, c: ^Corner, x, y: i64) {
	by := (1 << 30) / c.away
	c.x = i32(clamp((v.cx + x * by >> 14) >> 8, -1 << 21, 1 << 21))
	c.y = i32(clamp((v.cy + y * by >> 14) >> 8, -1 << 21, 1 << 21))
	c.z = i32(clamp(v.depth_from - (v.depth_by * by) >> 16, 0, FAR_DEPTH - 1))
}

// One that reaches behind the camera
@(private="file")
face_cut :: proc "contextless" (v: ^View, f: ^Facets, face: ^Face, color: u32) {
	kept: [4]Corner
	count := 0
	for i in 0 ..< 3 {
		p, q := f.places[face.points[i]] - v.eye, f.places[face.points[(i + 1) % 3]] - v.eye
		NEAR :: f32(NEAREST) / PLACES
		at := [3]f32{math.dot(p, v.right), -math.dot(p, v.up), math.dot(p, v.ahead)}
		to := [3]f32{math.dot(q, v.right), -math.dot(q, v.up), math.dot(q, v.ahead)}
		put :: proc "contextless" (v: ^View, c: ^Corner, at: [3]f32) {
			c.away = max(i64(at.z * PLACES), NEAREST)
			corner_place(v, c, i64(at.x * v.focal * PLACES), i64(at.y * v.focal * PLACES))
		}
		if at.z >= NEAR {
			put(v, &kept[count], at)
			count += 1
		}
		if (at.z >= NEAR) != (to.z >= NEAR) {
			put(v, &kept[count], at + (to - at) * ((NEAR - at.z) / (to.z - at.z)))
			count += 1
		}
	}
	for i in 1 ..< count - 1 {
		face_fill(&kept[0], &kept[i], &kept[i + 1], color)
	}
}

// A pixel belongs to the face that its middle is in.
@(private="file")
face_fill :: proc "contextless" (a, b, c: ^Corner, color: u32) {
	area := i64(b.x - a.x) * i64(c.y - a.y) - i64(b.y - a.y) * i64(c.x - a.x)
	if area >= 0 { // it shows its back: y goes down here
		return
	}
	p := [3]^Corner{a, b, c}
	if p[1].y < p[0].y { p[0], p[1] = p[1], p[0] }
	if p[2].y < p[0].y { p[0], p[2] = p[2], p[0] }
	if p[2].y < p[1].y { p[1], p[2] = p[2], p[1] }
	first, last := max((p[0].y + 127) >> 8, 0), min((p[2].y + 127) >> 8, i32(g_canvas.height))
	if first >= last {
		return
	}
	// Depth goes evenly over the screen.
	by_area := 256 / f64(area)
	dz1, dz2 := f64(b.z - a.z), f64(c.z - a.z)
	z_x := (dz1 * f64(c.y - a.y) - dz2 * f64(b.y - a.y)) * by_area
	z_y := (dz2 * f64(b.x - a.x) - dz1 * f64(c.x - a.x)) * by_area
	step_x, step_y := i64(z_x), i64(z_y)
	from := i64(a.z) - (step_x * i64(a.x - 128) + step_y * i64(a.y - 128)) >> 8
	slope :: #force_inline proc "contextless" (p, q: ^Corner) -> i64 { // of x, in 65536ths of a 256th
		return i64(q.x - p.x) << 24 / i64(q.y - p.y) if q.y != p.y else 0
	}
	long := slope(p[0], p[2])
	middle := (p[1].y + 127) >> 8
	least, most := i64(min(a.x, b.x, c.x)), i64(max(a.x, b.x, c.x))
	x_long := i64(p[0].x) << 16 + long * i64(first << 8 + 128 - p[0].y) >> 8
	four := Four_Pixels{color, color, color, color}
	steps := #simd[4]i32{0, i32(step_x), i32(2 * step_x), i32(3 * step_x)}
	width := g_canvas.width
	begun := i32(-1)
	x_short, short: i64
	#no_bounds_check for y in first ..< last {
		half := i32(0) if y < middle else 1
		if half != begun {
			begun = half
			from_, to_ := p[half], p[half + 1]
			short = slope(from_, to_)
			x_short = i64(from_.x) << 16 + short * i64(y << 8 + 128 - from_.y) >> 8
		}
		// Within the face, whatever a nearly level edge makes of it
		x0, x1 := clamp(x_long >> 16, least, most), clamp(x_short >> 16, least, most)
		if x0 > x1 {
			x0, x1 = x1, x0
		}
		x_long += long
		x_short += short
		left, right := max(int(x0 + 127) >> 8, 0), min(int(x1 + 127) >> 8, width)
		if left >= right {
			continue
		}
		row := int(y) * width
		colors, depths := g_canvas.pixels[row:], raw_data(g_canvas.depth[row:])
		z := from + step_x * i64(left) + step_y * i64(y)
		x := left
		for ; x + 4 <= right; x += 4 {
			start := i32(z)
			here := #simd[4]i32{start, start, start, start} + steps
			there := intrinsics.unaligned_load((^#simd[4]i32)(depths[x:]))
			nearer := intrinsics.simd_lanes_gt(there, here)
			intrinsics.unaligned_store((^#simd[4]i32)(depths[x:]), intrinsics.simd_select(nearer, here, there))
			old := intrinsics.unaligned_load((^Four_Pixels)(colors[x:]))
			intrinsics.unaligned_store((^Four_Pixels)(colors[x:]), intrinsics.simd_select(nearer, four, old))
			z += step_x * 4
		}
		for ; x < right; x += 1 {
			if i32(z) < depths[x] {
				depths[x], colors[x] = i32(z), color
			}
			z += step_x
		}
	}
}

colors_mix :: #force_inline proc "contextless" (a, b, share: u32) -> u32 { // `share` of 256 is b's
	odd := (a & 0xFF00FF) * (256 - share) + (b & 0xFF00FF) * share
	even := (a & 0xFF00) * (256 - share) + (b & 0xFF00) * share
	return odd >> 8 & 0xFF00FF | even >> 8 & 0xFF00
}

word_of :: proc "contextless" (color: math.Vector3) -> (word: u32) {
	for part in color {
		word = word << 8 | u32(clamp(part, 0, 1) * 255 + 0.5)
	}
	return
}
