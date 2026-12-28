#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// Vectors are plain arrays, so + - * / are built into the language. Most procedures here take any length and float type.
Vector2 :: [2]f32
Vector3 :: [3]f32
Vector4 :: [4]f32

// Primer 2.11
dot :: proc "contextless" (a, b: [$N]$T) -> (sum: T) where intrinsics.type_is_float(T) {
	for i in 0 ..< N {
		sum += a[i] * b[i]
	}
	return
}

// In space: a vector perpendicular to both. In the plane: a number, positive if b is counterclockwise from a, with y up.
// Primer 2.12
cross :: proc {
	cross_2,
	cross_3,
}

cross_2 :: proc "contextless" (a, b: [2]$T) -> T where intrinsics.type_is_float(T) {
	return a.x * b.y - a.y * b.x
}

cross_3 :: proc "contextless" (a, b: [3]$T) -> [3]T where intrinsics.type_is_float(T) {
	return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

// Avoids the square root of length, for comparisons
length_squared :: proc "contextless" (v: [$N]$T) -> T where intrinsics.type_is_float(T) {
	return dot(v, v)
}

length :: proc "contextless" (v: [$N]$T) -> T where intrinsics.type_is_float(T) {
	return sqrt(dot(v, v))
}

distance :: proc "contextless" (a, b: [$N]$T) -> T where intrinsics.type_is_float(T) {
	return length(b - a)
}

distance_squared :: proc "contextless" (a, b: [$N]$T) -> T where intrinsics.type_is_float(T) {
	return length_squared(b - a)
}

// Scales to length 1. Returns 0 unchanged.
normalize :: proc {
	normalize_vector,
	normalize_quaternion,
}

normalize_vector :: proc "contextless" (v: [$N]$T) -> [N]T where intrinsics.type_is_float(T) {
	size := length(v)
	return v / size if size != 0 else v
}

// Scales to a length between `low` and `high`. Returns 0 unchanged.
clamp_length :: proc "contextless" (v: [$N]$T, low, high: T) -> [N]T where intrinsics.type_is_float(T) {
	size := length(v)
	return v * (clamp(size, low, high) / size) if size != 0 else v
}

// The language's min, max, clamp and abs, applied to each component
min_each :: proc "contextless" (a, b: [$N]$T) -> (result: [N]T) {
	for &r, i in result {
		r = min(a[i], b[i])
	}
	return
}

max_each :: proc "contextless" (a, b: [$N]$T) -> (result: [N]T) {
	for &r, i in result {
		r = max(a[i], b[i])
	}
	return
}

clamp_each :: proc "contextless" (v, low, high: [$N]$T) -> [N]T {
	return min_each(max_each(v, low), high)
}

abs_each :: proc "contextless" (v: [$N]$T) -> (result: [N]T) {
	for &r, i in result {
		r = abs(v[i])
	}
	return
}

is_close_array :: proc "contextless" (a, b: [$N]$T, tolerance: T = 1e-6) -> bool where intrinsics.type_is_float(T) {
	for i in 0 ..< N {
		if !is_close_number(a[i], b[i], tolerance) {
			return false
		}
	}
	return true
}

// -- Directions --

// In the plane: by an angle, counterclockwise with y up. In space: about an axis, or by a quaternion, each of length 1. That
// is counterclockwise as seen when the axis points at the viewer.
rotate :: proc {
	rotate_2,
	rotate_axis,
	rotate_quaternion,
}

rotate_2 :: proc "contextless" (v: [2]$T, angle: T) -> [2]T where intrinsics.type_is_float(T) {
	s, c := sincos(angle)
	return {v.x * c - v.y * s, v.x * s + v.y * c}
}

// Rodrigues' formula: Primer 5.1.3
rotate_axis :: proc "contextless" (v, axis: [3]$T, angle: T) -> [3]T where intrinsics.type_is_float(T) {
	s, c := sincos(angle)
	return v * c + cross_3(axis, v) * s + axis * (dot(axis, v) * (1 - c))
}

// The angle of a vector from the x axis, from -PI to PI. from_angle is the inverse.
angle_of :: proc "contextless" (v: [2]$T) -> T where intrinsics.type_is_float(T) {
	return atan2(v.y, v.x)
}

from_angle :: proc "contextless" (angle: $T) -> [2]T where intrinsics.type_is_float(T) {
	s, c := sincos(angle)
	return {c, s}
}

// In the plane: the rotation from a to b, from -PI to PI. In space, where it has no sign: from 0 to PI.
angle_between :: proc {
	angle_between_2,
	angle_between_3,
}

angle_between_2 :: proc "contextless" (a, b: [2]$T) -> T where intrinsics.type_is_float(T) {
	return atan2(cross_2(a, b), dot(a, b))
}

angle_between_3 :: proc "contextless" (a, b: [3]$T) -> T where intrinsics.type_is_float(T) {
	return atan2(length(cross_3(a, b)), dot(a, b))
}

// In the plane: v rotated by a quarter turn counterclockwise. In space: any vector perpendicular to v.
perpendicular :: proc {
	perpendicular_2,
	perpendicular_3,
}

perpendicular_2 :: proc "contextless" (v: [2]$T) -> [2]T where intrinsics.type_is_float(T) {
	return {-v.y, v.x}
}

perpendicular_3 :: proc "contextless" (v: [3]$T) -> [3]T where intrinsics.type_is_float(T) {
	size := abs_each(v)
	switch min(size.x, size.y, size.z) { // the cross product of v and the axis it is least parallel to
	case size.x: return {0, v.z, -v.y}
	case size.y: return {-v.z, 0, v.x}
	}
	return {v.y, -v.x, 0}
}

// The component of v parallel to `along`, which must not be 0. Primer 2.11.2
project :: proc "contextless" (v, along: [$N]$T) -> [N]T where intrinsics.type_is_float(T) {
	return along * (dot(v, along) / dot(along, along))
}

// The component of v perpendicular to `along`. With the normal of a wall, it turns a move into the wall into a slide.
reject :: proc "contextless" (v, along: [$N]$T) -> [N]T where intrinsics.type_is_float(T) {
	return v - project(v, along)
}

// The direction of v after a bounce off a surface. `normal` must have length 1. GLSL 8.5
reflect :: proc "contextless" (v, normal: [$N]$T) -> [N]T where intrinsics.type_is_float(T) {
	return v - normal * (2 * dot(v, normal))
}

// The direction of a ray of light behind a surface, by Snell's law. `ratio` is the refractive index before the surface
// divided by that behind it. Both vectors must have length 1. Returns 0 for total internal reflection. GLSL 8.5.1
refract :: proc "contextless" (v, normal: [$N]$T, ratio: T) -> [N]T where intrinsics.type_is_float(T) {
	along := dot(v, normal)
	rest := 1 - ratio * ratio * (1 - along * along)
	if rest < 0 {
		return {}
	}
	return v * ratio - normal * (ratio * along + sqrt(rest))
}

// Makes both perpendicular and of length 1. Only b changes its direction. Gram-Schmidt: Primer 6.3.3
orthonormalize :: proc "contextless" (a, b: [3]$T) -> (first, second: [3]T) where intrinsics.type_is_float(T) {
	first = normalize_vector(a)
	return first, normalize_vector(reject(b, first))
}

// Moves from `from` towards `to` by at most `step`, without passing it.
move_towards :: proc {
	move_towards_number,
	move_towards_vector,
}

move_towards_number :: proc "contextless" (from, to, step: $T) -> T where intrinsics.type_is_float(T) {
	return to if abs(to - from) <= step else from + copy_sign(step, to - from)
}

move_towards_vector :: proc "contextless" (from, to: [$N]$T, step: T) -> [N]T where intrinsics.type_is_float(T) {
	left := distance(from, to)
	return to if left <= step else from + (to - from) * (step / left)
}
