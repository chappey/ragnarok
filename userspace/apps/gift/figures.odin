package gift

import "lib:math"

/*
Beasts and riders made of lights. A figure is a list of bones, and each bone has lights around it that never move against
it. For a picture only the bones are placed: what they do to the matrix of the camera, points_draw then does for free.
Forward is x, up is y, and a figure is about as high as 2.
*/

BONES_MOST :: 64
FIGURE_POINTS_MOST :: 40_000

Bone :: struct {
	from, to: Vector3,
	thick:    [2]f32, // radius at both ends
	flat:     f32, // how thick it is to the sides, as a share of that
}

Figure :: struct {
	bones:  [BONES_MOST]Bone,
	first:  [BONES_MOST + 1]i32, // of g_figure_points
	count:  int,
}

Beast :: struct { // how it is right now
	stride: f32, // turns of its legs
	jaw:    f32, // from 0 to 1
}

g_figure_points: [FIGURE_POINTS_MOST]Point
g_figure_point_count: int
g_wolf, g_steed, g_rider: Figure // steed: with eight legs, and who sits on it. rider: any other horse and its rider

LONG :: 100.0 // of a bone in its own places

@(private="file")
bone :: proc "contextless" (f: ^Figure, from, to: Vector3, thick0, thick1: f32, flat: f32 = 1) {
	if f.count < BONES_MOST {
		f.bones[f.count] = {from, to, {thick0, thick1}, flat}
		f.count += 1
	}
}

// Two bones that reach from a hip to a foot. The knee goes forward or, if `bends` is below 0, back.
@(private="file")
leg :: proc "contextless" (f: ^Figure, hip, foot: Vector3, upper, lower, thick, bends: f32) {
	d := foot - hip
	far := clamp(math.length(d), 0.05, upper + lower - 0.001)
	d = math.normalize(d)
	along := (upper * upper - lower * lower + far * far) / (2 * far)
	out := math.sqrt(max(upper * upper - along * along, 0)) * bends
	knee := hip + d * along + Vector3{-d.y, d.x, 0} * out
	bone(f, hip, knee, thick, thick * 0.55, 0.7)
	bone(f, knee, hip + d * far, thick * 0.55, thick * 0.32, 0.8)
}

// Where a foot is in a gallop: on the ground it goes back, and then it swings forward again.
@(private="file")
foot_at :: proc "contextless" (turn, reach, lift: f32) -> [2]f32 {
	t := turn - math.floor(turn)
	GROUND :: 0.36
	if t < GROUND {
		return {reach * (1 - 2 * t / GROUND), 0}
	}
	t = (t - GROUND) / (1 - GROUND)
	smooth := t * t * (3 - 2 * t)
	return {reach * (2 * smooth - 1), lift * math.sin(t * math.PI)}
}

wolf_pose :: proc "contextless" (f: ^Figure, b: Beast) {
	f.count = 0
	turn := b.stride * math.TAU
	bend := math.sin(turn) // the back goes up when the legs come together
	hop := 0.10 * math.sin(turn + 0.9)
	rump := Vector3{-0.86 + 0.10 * bend, 1.06 + hop - 0.05 * bend, 0}
	back := Vector3{-0.08, 1.20 + hop + 0.12 * bend, 0}
	chest := Vector3{0.72 - 0.10 * bend, 1.08 + hop + 0.02 * bend, 0}
	neck := chest + {0.40, 0.24 + 0.04 * bend, 0}
	head := neck + {0.26, 0.08, 0}
	bone(f, rump, back, 0.21, 0.19, 0.75)
	bone(f, back, chest, 0.20, 0.32, 0.75)
	bone(f, chest, neck, 0.30, 0.19, 0.8)
	bone(f, chest + {-0.14, 0.12, 0}, neck + {-0.10, 0.10, 0}, 0.24, 0.17, 0.7) // its mane
	bone(f, neck, head, 0.19, 0.155, 0.85)
	bone(f, head + {0.02, 0.02, 0}, head + {0.46, 0.00 + 0.16 * b.jaw, 0}, 0.13, 0.045, 0.7) // the upper jaw, then the lower one
	bone(f, head + {0.02, -0.07, 0}, head + {0.40, -0.09 - 0.36 * b.jaw, 0}, 0.075, 0.03, 0.7)
	for side in ([2]f32{-1, 1}) {
		bone(f, head + {-0.08, 0.10, 0.08 * side}, head + {-0.22, 0.32, 0.11 * side}, 0.08, 0.015, 0.6)
	}
	tail := rump + {-0.20, 0.02, 0}
	bone(f, rump, tail, 0.18, 0.09)
	for i in 0 ..< 3 {
		next := tail + {-0.27, 0.02 + 0.08 * math.sin(turn - 1.1 - f32(i) * 0.9), 0}
		bone(f, tail, next, 0.10 + 0.03 * f32(i % 2), 0.13 - 0.045 * f32(i))
		tail = next
	}
	PHASES :: [4]f32{0.00, 0.10, 0.46, 0.58} // hind legs, then those in front
	phases := PHASES
	for phase, i in phases {
		side := f32(i % 2) * 2 - 1
		at := foot_at(b.stride + phase, 0.62, 0.42)
		hip := (rump + {0.02, -0.06, 0.13 * side}) if i < 2 else (chest + {0.02, -0.12, 0.14 * side})
		foot := Vector3{hip.x + at.x + (0.05 if i < 2 else 0.12), at.y + 0.06, 0.12 * side}
		leg(f, hip, foot, 0.58, 0.60, 0.17 if i < 2 else 0.14, 1 if i < 2 else -1)
		bone(f, foot, foot + {0.13, -0.03, 0}, 0.055, 0.04)
	}
}

steed_pose :: proc "contextless" (f: ^Figure, b: Beast, legs: int, crowned: bool) {
	f.count = 0
	turn := b.stride * math.TAU
	hop := 0.09 * math.sin(turn + 0.7)
	rock := 0.07 * math.sin(turn)
	rump := Vector3{-0.78, 1.42 + hop - rock, 0}
	chest := Vector3{0.62, 1.40 + hop + rock, 0}
	neck := chest + {0.50, 0.62 - rock, 0}
	head := neck + {0.10, 0.06, 0}
	bone(f, rump, (rump + chest) / 2 + {0, -0.04, 0}, 0.37, 0.34, 0.8)
	bone(f, (rump + chest) / 2 + {0, -0.04, 0}, chest, 0.34, 0.36, 0.8)
	bone(f, chest + {0.08, 0.06, 0}, neck, 0.29, 0.15, 0.7)
	bone(f, head, head + {0.42, -0.30, 0}, 0.16, 0.085, 0.7)
	bone(f, head + {-0.03, 0.10, 0.06}, head + {-0.05, 0.28, 0.06}, 0.05, 0.01)
	bone(f, head + {-0.03, 0.10, -0.06}, head + {-0.05, 0.28, -0.06}, 0.05, 0.01)
	mane := neck + {-0.06, 0.12, 0}
	for i in 0 ..< 3 { // it flies in the wind, as the tail does
		at := math.lerp(mane, chest + {-0.10, 0.36, 0}, f32(i) / 3)
		bone(f, at, at + {-0.34, 0.10 + 0.07 * math.sin(turn * 1.0 + f32(i) * 1.4), 0}, 0.10, 0.02, 0.5)
	}
	tail := rump + {-0.30, 0.12, 0}
	for i in 0 ..< 4 {
		next := tail + {-0.26, -0.06 + 0.10 * math.sin(turn - f32(i) * 0.9), 0}
		bone(f, tail, next, 0.10 + 0.02 * f32(i), 0.11 if i < 3 else 0.02, 0.6)
		tail = next
	}
	for i in 0 ..< legs {
		hind := i < legs / 2
		number := f32(i % (legs / 2))
		side := f32(i % 2) * 2 - 1
		phase := (0.0 if hind else 0.45) + number * (0.13 if legs == 8 else 0.11)
		at := foot_at(b.stride + phase, 0.70, 0.52)
		hip := (rump + {0.02 + 0.16 * (number - 1.5) * (1 if legs == 8 else 0), -0.12, 0.17 * side}) if hind else (chest + {-0.02 + 0.16 * (number - 1.5) * (1 if legs == 8 else 0), -0.16, 0.16 * side})
		foot := Vector3{hip.x + at.x + (0 if hind else 0.12), at.y + 0.08, 0.15 * side}
		leg(f, hip, foot, 0.70, 0.76, 0.18 if hind else 0.15, 1 if hind else -1)
		bone(f, foot, foot + {0.09, -0.07, 0}, 0.07, 0.085)
	}
	// Who rides it
	seat := (rump + chest) / 2 + Vector3{0.02, 0.34, 0}
	chin := seat + {0.14 + rock * 0.6, 0.72, 0}
	bone(f, seat, chin, 0.21, 0.25, 1.1)
	bone(f, chin + {0.02, 0.10, 0}, chin + {0.05, 0.30, 0}, 0.13, 0.13)
	bone(f, chin + {-0.02, 0.0, 0.06}, chin + {0.16, -0.22, 0}, 0.12, 0.02) // his beard
	if crowned { // a wide hat, as he wears when nobody shall know him
		hat := chin + {0.04, 0.38, 0}
		bone(f, hat + {-0.30, -0.02, 0}, hat + {0.32, 0.02, 0}, 0.045, 0.045, 5)
		bone(f, hat, hat + {-0.10, 0.34, 0}, 0.15, 0.02)
	} else {
		bone(f, chin + {0.03, 0.30, 0}, chin + {0.03, 0.44, 0}, 0.14, 0.03)
	}
	hand := chin + {0.36, 0.06, 0.22}
	bone(f, chin + {0, -0.06, 0.18}, hand, 0.09, 0.05)
	bone(f, hand + {-1.05, -0.20, 0}, hand + {1.55, 0.30, 0}, 0.02, 0.02) // the spear
	bone(f, hand + {1.45, 0.28, 0}, hand + {1.85, 0.36, 0}, 0.07, 0.005)
	cloak := chin + {-0.12, -0.02, 0}
	for i in 0 ..< 3 {
		next := cloak + {-0.42, -0.10 + 0.13 * math.sin(turn * 1.0 - f32(i) * 1.1), 0}
		bone(f, cloak, next, 0.17 + 0.07 * f32(i), 0.24 + 0.05 * f32(i) if i < 2 else 0.06, 1.2)
		cloak = next
	}
	bone(f, seat + {0, -0.06, 0.24}, seat + {0.24, -0.52, 0.30}, 0.12, 0.08)
	bone(f, seat + {0.24, -0.52, 0.30}, seat + {0.10, -0.94, 0.30}, 0.08, 0.05)
}

// Puts lights around the bones, as many as there is room for on them.
@(private="file")
figure_fill :: proc "contextless" (f: ^Figure, count: int, r: ^math.Random) {
	sizes: [BONES_MOST]f32
	total: f32
	for b, i in f.bones[:f.count] {
		sizes[i] = math.distance(b.from, b.to) * (b.thick.x + b.thick.y + 0.05) + b.thick.x * b.thick.x
		total += sizes[i]
	}
	for b, i in f.bones[:f.count] {
		f.first[i] = i32(g_figure_point_count)
		long := max(math.distance(b.from, b.to), 0.01)
		for _ in 0 ..< int(sizes[i] / total * f32(count)) {
			if g_figure_point_count == FIGURE_POINTS_MOST {
				break
			}
			u := math.random_float(r, -0.03, 1.03)
			s, c := math.sincos(math.TAU * math.random_unit(r))
			kind := math.random_int(r, 0, 32)
			radius := math.lerp(b.thick.x, b.thick.y, u)
			if math.random_chance(r, 0.22) { // some are within
				radius *= math.random_unit(r)
				kind += 32
			} else if math.random_chance(r, 0.05) {
				kind += 64
			}
			// Only the first two have the length of the bone as their measure, so the thickness is divided by it.
			LIMIT :: 1.27
			g_figure_points[g_figure_point_count] = {
				i16(u * LONG * PLACES),
				i16(clamp(c * radius / long, -LIMIT, LIMIT) * LONG * PLACES),
				i16(clamp(s * radius * b.flat / long, -LIMIT, LIMIT) * LONG * PLACES),
				u8(kind), u8(math.random_int(r, 10, 20)),
			}
			g_figure_point_count += 1
		}
	}
	f.first[f.count] = i32(g_figure_point_count)
}

figures_open :: proc "contextless" () {
	r := math.Random{state = 8}
	wolf_pose(&g_wolf, {})
	figure_fill(&g_wolf, 9000, &r)
	steed_pose(&g_steed, {}, 8, true)
	figure_fill(&g_steed, 11_000, &r)
	steed_pose(&g_rider, {}, 4, false)
	figure_fill(&g_rider, 6000, &r)
}

// Draws one as it was posed last: at a place, looking along `ahead`, so large.
figure_draw :: proc "contextless" (v: ^View, f: ^Figure, at, ahead: Vector3, size: f32, palette: ^Palette, large: i64, step := 1, tests := true) {
	forward := math.normalize(ahead)
	side := math.normalize(math.cross(forward, Vector3{0, 1, 0}))
	up := math.cross(side, forward)
	if !view_sees(v, at + up * size, size * 2.2) {
		return
	}
	for &b, i in f.bones[:f.count] {
		points := g_figure_points[f.first[i]:f.first[i + 1]]
		if len(points) == 0 {
			continue
		}
		along := b.to - b.from
		long := math.length(along)
		along /= max(long, 0.001)
		wide := Vector3{0, 0, 1}
		high := math.normalize(math.cross(wide, along))
		wide = math.cross(along, high)
		to_world :: #force_inline proc "contextless" (p, forward, up, side: Vector3) -> Vector3 {
			return forward * p.x + up * p.y + side * p.z
		}
		SCALE :: 1.0 / LONG
		grown := size * long * SCALE
		x, y, z := to_world(along, forward, up, side) * grown, to_world(high, forward, up, side) * grown, to_world(wide, forward, up, side) * grown
		origin := at + to_world(b.from, forward, up, side) * size
		own := v^
		row :: #force_inline proc "contextless" (m: [4]i64, x, y, z, origin: Vector3) -> [4]i64 {
			a := Vector3{f32(m[0]), f32(m[1]), f32(m[2])}
			return {i64(math.dot(a, x)), i64(math.dot(a, y)), i64(math.dot(a, z)), i64(math.dot(a, origin) * PLACES) + m[3]}
		}
		own.x, own.y, own.z = row(v.x, x, y, z, origin), row(v.y, x, y, z, origin), row(v.z, x, y, z, origin)
		points_draw(&own, points, palette, large, step, tests)
	}
}

// -- Ravens --

g_raven_places: [32]Vector3
g_raven_faces: [48]Face

// Two wings, a body, a beak and a tail, black against whatever is behind them
raven_draw :: proc "contextless" (v: ^View, w: ^Weather, at, ahead: Vector3, size, flap: f32) {
	f := Facets{places = g_raven_places[:], faces = g_raven_faces[:]}
	forward := math.normalize(ahead)
	side := math.normalize(math.cross(forward, Vector3{0, 1, 0}))
	up := math.cross(side, forward)
	put :: proc "contextless" (f: ^Facets, at, forward, up, side: Vector3, size, x, y, z: f32) -> u16 {
		return facet_place(f, at + (forward * x + up * y + side * z) * size)
	}
	// The wing goes down fast and comes up slowly.
	turn := flap * math.TAU
	lift := math.sin(turn + 0.5 * math.sin(turn))
	outer := math.sin(turn - 0.9)
	BLACK :: Vector3{0.10, 0.10, 0.14}
	beak := put(&f, at, forward, up, side, size, 0.62, 0.02, 0)
	head := put(&f, at, forward, up, side, size, 0.38, 0.13, 0)
	throat := put(&f, at, forward, up, side, size, 0.30, -0.10, 0)
	back := put(&f, at, forward, up, side, size, -0.10, 0.10, 0)
	belly := put(&f, at, forward, up, side, size, -0.10, -0.13, 0)
	rear := put(&f, at, forward, up, side, size, -0.45, 0.02, 0)
	tail0 := put(&f, at, forward, up, side, size, -0.90, 0.02, -0.17)
	tail1 := put(&f, at, forward, up, side, size, -0.90, 0.02, 0.17)
	both :: proc "contextless" (f: ^Facets, a, b, c: u16) {
		facet_add(f, a, b, c, BLACK)
		facet_add(f, a, c, b, BLACK)
	}
	both(&f, beak, head, throat)
	both(&f, head, back, belly)
	both(&f, back, rear, belly)
	both(&f, rear, tail0, tail1)
	for z in ([2]f32{-1, 1}) {
		root0 := put(&f, at, forward, up, side, size, 0.26, 0.05, 0.07 * z)
		root1 := put(&f, at, forward, up, side, size, -0.26, 0.04, 0.07 * z)
		wrist0 := put(&f, at, forward, up, side, size, 0.42, 0.05 + 0.27 * lift, 0.55 * z)
		wrist1 := put(&f, at, forward, up, side, size, -0.36, 0.03 + 0.25 * lift, 0.52 * z)
		// Three long feathers with gaps between them, so that a raised wing is no slab from the side
		feathers: [5]u16
		for q, i in ([5][2]f32{{0.20, 1.16}, {0.05, 0.80}, {-0.12, 1.20}, {-0.17, 0.74}, {-0.42, 1.02}}) {
			beyond := (q.y - 0.55) / 0.57
			feathers[i] = put(&f, at, forward, up, side, size, q.x, 0.05 + (0.27 + 0.06 * beyond) * lift + 0.27 * beyond * outer, q.y * z)
		}
		both(&f, root0, wrist0, wrist1)
		both(&f, root0, wrist1, root1)
		both(&f, wrist0, feathers[0], feathers[1])
		both(&f, wrist0, feathers[1], wrist1)
		both(&f, feathers[1], feathers[2], feathers[3])
		both(&f, feathers[1], feathers[3], wrist1)
		both(&f, feathers[3], feathers[4], wrist1)
	}
	facets_measure(&f)
	facets_light(&f, w)
	facets_draw(v, &f, w)
}
