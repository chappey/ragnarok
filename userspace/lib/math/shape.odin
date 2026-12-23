#+vet !unused-procedures
package lib_math

/*
What touches, and where. Shapes are the same in the plane, with N = 2, as in space, with N = 3: a circle is
a sphere, and a rectangle a box. What only touches from outside counts as touching.
*/

// Along the axes, with low <= high on each
Box :: struct($N: int) {
	low, high: [N]f32,
}

Box2 :: Box(2)
Box3 :: Box(3)

// The points p with dot(normal, p) = offset. The normal has length 1.
Plane :: struct {
	normal: Vector3,
	offset: f32,
}

// Where a ray meets something: origin + direction * t
Hit :: struct($N: int) {
	t:      f32,
	point:  [N]f32,
	normal: [N]f32, // of length 1, against the ray
}

// -- Boxes --

box_around :: proc "contextless" (points: [][$N]f32) -> (box: Box(N)) {
	for p, i in points {
		box = {p, p} if i == 0 else {min_each(box.low, p), max_each(box.high, p)}
	}
	return
}

box_center :: proc "contextless" (box: Box($N)) -> [N]f32 {
	return (box.low + box.high) / 2
}

box_size :: proc "contextless" (box: Box($N)) -> [N]f32 {
	return box.high - box.low
}

// By that much on every side
box_grow :: proc "contextless" (box: Box($N), by: [N]f32) -> Box(N) {
	return {box.low - by, box.high + by}
}

box_union :: proc "contextless" (a, b: Box($N)) -> Box(N) {
	return {min_each(a.low, b.low), max_each(a.high, b.high)}
}

// What both have, if they touch
box_intersection :: proc "contextless" (a, b: Box($N)) -> (both: Box(N), ok: bool) {
	if !box_touches_box(a, b) {
		return
	}
	return {max_each(a.low, b.low), min_each(a.high, b.high)}, true
}

// -- The nearest point, from which distances and most of the tests follow --

// Primer A.5
nearest_in_box :: proc "contextless" (p: [$N]f32, box: Box(N)) -> [N]f32 {
	return clamp_each(p, box.low, box.high)
}

// Also as a share of the way from a to b. Primer A.2
nearest_on_segment :: proc "contextless" (p, a, b: [$N]f32) -> (point: [N]f32, t: f32) {
	along := b - a
	if size := length_squared(along); size > 0 {
		t = clamp(dot(p - a, along) / size, 0, 1)
	}
	return a + along * t, t
}

// What is not above the triangle is nearest to one of its edges.
nearest_in_triangle :: proc "contextless" (p, a, b, c: [$N]f32) -> [N]f32 {
	w := barycentric(p, a, b, c)
	if w.x >= 0 && w.y >= 0 && w.z >= 0 {
		return a * w.x + b * w.y + c * w.z
	}
	best, _ := nearest_on_segment(p, a, b)
	for edge in ([2][2][N]f32{{b, c}, {c, a}}) {
		if point, _ := nearest_on_segment(p, edge[0], edge[1]); distance_squared(p, point) < distance_squared(p, best) {
			best = point
		}
	}
	return best
}

// The two nearest points of two segments. For capsules, compare their distance with both radii.
// Eberly 2018, Robust computation of distance between line segments, has the formula for t. Instead of his search
// through nine cases, the nearest point is looked up on b, and from there on a.
nearest_of_segments :: proc "contextless" (a0, a1, b0, b1: [$N]f32) -> (on_a, on_b: [N]f32) {
	a, b, between := widen(a1) - widen(a0), widen(b1) - widen(b0), widen(a0) - widen(b0)
	aa, bb, ab := dot(a, a), dot(b, b), dot(a, b)
	t: f32
	if across := aa * bb - ab * ab; across > 1e-13 * aa * bb { // not parallel
		t = f32(clamp((ab * dot(b, between) - bb * dot(a, between)) / across, 0, 1))
	}
	on_b, _ = nearest_on_segment(a0 + (a1 - a0) * t, b0, b1)
	on_a, _ = nearest_on_segment(on_b, a0, a1)
	return
}

// Barycentric coordinates: how much of each corner is in p, which is their sum with these weights. In the
// triangle none is below 0. Primer 9.6.4, but by dot products as in raymath, so that it is the same for any N.
barycentric :: proc "contextless" (p, a, b, c: [$N]f32) -> Vector3 {
	ab, ac, ap := widen(b) - widen(a), widen(c) - widen(a), widen(p) - widen(a)
	bb, bc, cc := dot(ab, ab), dot(ab, ac), dot(ac, ac)
	pb, pc := dot(ap, ab), dot(ap, ac)
	area := bb * cc - bc * bc
	v, w := (cc * pb - bc * pc) / area, (bb * pc - bc * pb) / area
	return {f32(1 - v - w), f32(v), f32(w)}
}

// In 64 bits, for products of products: the area of a thin triangle is all rounding in 32.
@(private)
widen :: proc "contextless" (v: [$N]f32) -> (wide: [N]f64) {
	for x, i in v {
		wide[i] = f64(x)
	}
	return
}

// Above 0 on the side of the normal. Primer 9.5.4
plane_distance :: proc "contextless" (plane: Plane, p: Vector3) -> f32 {
	return dot(plane.normal, p) - plane.offset
}

// The normal is towards whoever sees the points counterclockwise. Primer 9.5.2
plane_through :: proc "contextless" (a, b, c: Vector3) -> Plane {
	normal := normalize_vector(cross_3(b - a, c - a))
	return {normal, dot(normal, a)}
}

// Above 0 if p is left of the line from a to b, with y up. 0 is on it.
line_side :: proc "contextless" (p, a, b: Vector2) -> f32 {
	return cross_2(b - a, p - a)
}

// -- Is it in there? --

box_contains :: proc "contextless" (box: Box($N), p: [N]f32) -> bool {
	return nearest_in_box(p, box) == p
}

sphere_contains :: proc "contextless" (center: [$N]f32, radius: f32, p: [N]f32) -> bool {
	return distance_squared(center, p) <= radius * radius
}

// One without an area contains nothing.
triangle_contains :: proc "contextless" (a, b, c, p: Vector2) -> bool {
	x, y, z := line_side(p, a, b), line_side(p, b, c), line_side(p, c, a)
	flat := x == 0 && y == 0 && z == 0
	return !flat && (x >= 0 && y >= 0 && z >= 0 || x <= 0 && y <= 0 && z <= 0)
}

// Of any shape. A line from p to the right leaves it as often as it enters it, or once more. PNPOLY by Franklin,
// https://wrfranklin.org/Research/Short_Notes/pnpoly.html, with the side of the edge in place of a division
polygon_contains :: proc "contextless" (corners: []Vector2, p: Vector2) -> (inside: bool) {
	for a, i in corners {
		b := corners[(i + 1) % len(corners)]
		if (a.y > p.y) != (b.y > p.y) && (line_side(p, a, b) > 0) == (b.y > a.y) {
			inside = !inside
		}
	}
	return
}

// -- Do they touch? --

// Primer A.17
box_touches_box :: proc "contextless" (a, b: Box($N)) -> bool {
	for i in 0 ..< N {
		if a.low[i] > b.high[i] || b.low[i] > a.high[i] {
			return false
		}
	}
	return true
}

// Arvo's test: Primer A.14
box_touches_sphere :: proc "contextless" (box: Box($N), center: [N]f32, radius: f32) -> bool {
	return sphere_contains(center, radius, nearest_in_box(center, box))
}

box_touches_segment :: proc "contextless" (box: Box($N), a, b: [N]f32) -> bool {
	enter, leave, _, _ := box_span(box, a, b - a)
	return enter <= leave && enter <= 1 && leave >= 0
}

sphere_touches_sphere :: proc "contextless" (a: [$N]f32, radius_a: f32, b: [N]f32, radius_b: f32) -> bool {
	return sphere_contains(a, radius_a + radius_b, b)
}

sphere_touches_segment :: proc "contextless" (center: [$N]f32, radius: f32, a, b: [N]f32) -> bool {
	point, _ := nearest_on_segment(center, a, b)
	return sphere_contains(center, radius, point)
}

sphere_touches_triangle :: proc "contextless" (center: [$N]f32, radius: f32, a, b, c: [N]f32) -> bool {
	return sphere_contains(center, radius, nearest_in_triangle(center, a, b, c))
}

// Where two lines cross: at a + along_a * t and at b + along_b * u. Parallel ones do not.
lines_cross :: proc "contextless" (a, along_a, b, along_b: Vector2) -> (t, u: f32, ok: bool) {
	across := cross_2(along_a, along_b)
	if across == 0 {
		return
	}
	return cross_2(b - a, along_b) / across, cross_2(b - a, along_a) / across, true
}

segments_cross :: proc "contextless" (a0, a1, b0, b1: Vector2) -> (point: Vector2, ok: bool) {
	t, u := lines_cross(a0, a1 - a0, b0, b1 - b0) or_return
	return a0 + (a1 - a0) * t, t >= 0 && t <= 1 && u >= 0 && u <= 1
}

// -- Rays. A direction can have any length, and t counts in it: for a move, up to 1 is within the move. --

// Primer A.9
ray_plane :: proc "contextless" (origin, direction: Vector3, plane: Plane) -> (hit: Hit(3), ok: bool) {
	closer := -dot(plane.normal, direction)
	if closer == 0 {
		return
	}
	return hit_at(origin, direction, plane_distance(plane, origin) / closer, plane.normal)
}

// From inside it is where the ray leaves. Primer A.12
ray_sphere :: proc "contextless" (origin, direction, center: [$N]f32, radius: f32) -> (hit: Hit(N), ok: bool) {
	size := length(direction)
	if size == 0 {
		return
	}
	along := direction / size
	nearest := dot(center - origin, along)
	beside := length_squared(center - origin - along * nearest) // more exact than a difference of squares
	if beside > radius * radius {
		return
	}
	half := sqrt(radius * radius - beside)
	t := nearest - half if nearest >= half else nearest + half
	return hit_at(origin, direction, t / size, origin + along * t - center)
}

// From inside it is where the ray leaves. By slabs: PBR 6.1.2, https://pbr-book.org/4ed
ray_box :: proc "contextless" (origin, direction: [$N]f32, box: Box(N)) -> (hit: Hit(N), ok: bool) {
	enter, leave, enter_axis, leave_axis := box_span(box, origin, direction)
	if enter > leave || leave < 0 || direction == 0 {
		return
	}
	normal: [N]f32
	normal[enter_axis if enter >= 0 else leave_axis] = 1
	return hit_at(origin, direction, enter if enter >= 0 else leave, normal)
}

// From either side. Möller and Trumbore 1997, Fast, minimum storage ray-triangle intersection, as in
// https://github.com/erich666/jgt-code, Volume_02/Number_1/Moller1997a
ray_triangle :: proc "contextless" (origin, direction, a, b, c: Vector3) -> (hit: Hit(3), ok: bool) {
	ab, ac, from := b - a, c - a, origin - a
	p, q := cross_3(direction, ac), cross_3(from, ab)
	volume := dot(ab, p)
	if volume == 0 {
		return
	}
	u, v := dot(from, p) / volume, dot(direction, q) / volume
	if u < 0 || v < 0 || u + v > 1 {
		return
	}
	return hit_at(origin, direction, dot(ac, q) / volume, cross_3(ab, ac))
}

// A wall in the plane, from either side
ray_segment :: proc "contextless" (origin, direction, a, b: Vector2) -> (hit: Hit(2), ok: bool) {
	t, u := lines_cross(origin, direction, a, b - a) or_return
	if u < 0 || u > 1 {
		return
	}
	return hit_at(origin, direction, t, perpendicular_2(b - a))
}

// A box that moves until it touches another: a ray against their Minkowski sum. If they overlap already it can
// leave, and there is no hit.
// Moved by `by * hit.t`, a box of any speed is outside of what it hits, at most a millionth of the largest coordinate
// away. An overlap of up to two millionths is a touch: it stops a box that moves on into the other, but not one that
// slides along it, also from one tile of a floor to the next. Into a gap of just its own size a box may not get.
// Whoever slides does best to move along each axis on its own. In a move along both, where a corner meets a corner,
// the normal can be of either side, so the box can stick to a seam of the floor.
// For a ball and a sphere, it is a ray and a sphere with both radii.
sweep_box :: proc "contextless" (moving: Box($N), by: [N]f32, still: Box(N)) -> (hit: Hit(N), ok: bool) {
	half, center := box_size(moving) / 2, box_center(moving)
	margin: [N]f32 // more than rounding does to a move from here to there
	for &x, i in margin {
		x = 5e-7 * (abs(moving.low[i]) + abs(moving.high[i]) + abs(still.low[i]) + abs(still.high[i]))
	}
	slack := min_each(margin, half) // the box is that much smaller, so that one that touches is outside
	enter, leave, axis, _ := box_span(box_grow(still, half - slack), center, by)
	// Half a margin before it: whoever comes from far has more rounding than there is slack near 0.
	t := enter - (slack[axis] + margin[axis] / 2) / abs(by[axis])
	if enter < 0 || enter > leave || !(t <= 1) { // no number if it hardly moves
		return
	}
	normal: [N]f32
	normal[axis] = 1
	return hit_at(center, by, max(t, 0), normal)
}

@(private)
hit_at :: proc "contextless" (origin, direction: [$N]f32, t: f32, normal: [N]f32) -> (hit: Hit(N), ok: bool) {
	facing := normalize_vector(normal)
	return {t, origin + direction * t, -facing if dot(facing, direction) > 0 else facing}, t >= 0
}

// From where to where a line is between the two sides of a box, on every axis
@(private)
box_span :: proc "contextless" (box: Box($N), origin, direction: [N]f32) -> (enter, leave: f32, enter_axis, leave_axis: int) {
	enter, leave = f32(-INF), f32(INF)
	for i in 0 ..< N {
		if direction[i] == 0 {
			if origin[i] < box.low[i] || origin[i] > box.high[i] {
				return 1, 0, 0, 0
			}
			continue
		}
		first, second := (box.low[i] - origin[i]) / direction[i], (box.high[i] - origin[i]) / direction[i]
		if first > second {
			first, second = second, first
		}
		if first > enter {
			enter, enter_axis = first, i
		}
		if second < leave {
			leave, leave_axis = second, i
		}
	}
	return
}

// -- What a camera sees --

// The six sides of what `projection * view` shows, with their normals to the inside.
// Gribb and Hartmann 2001, Fast extraction of viewing frustum planes from the world-view-projection matrix, 3
frustum_planes :: proc "contextless" (m: Matrix4) -> (planes: [6]Plane) {
	rows := transpose(m)
	for &plane, i in planes {
		side := rows[3] + rows[i / 2] * (1 if i % 2 == 0 else -1)
		size := length(side.xyz)
		plane = {side.xyz / size, -side.w / size}
	}
	return
}

// False only if nothing of it is seen. Near a corner it can be true all the same.
frustum_touches_box :: proc "contextless" (planes: [6]Plane, box: Box3) -> bool {
	for plane in planes {
		farthest: Vector3
		for &x, i in farthest {
			x = box.high[i] if plane.normal[i] > 0 else box.low[i]
		}
		if plane_distance(plane, farthest) < 0 {
			return false
		}
	}
	return true
}

frustum_touches_sphere :: proc "contextless" (planes: [6]Plane, center: Vector3, radius: f32) -> bool {
	for plane in planes {
		if plane_distance(plane, center) < -radius {
			return false
		}
	}
	return true
}
