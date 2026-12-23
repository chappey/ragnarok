#+vet !unused-procedures
package lib_math

import "base:intrinsics"

/*
The language multiplies matrices, and a matrix with a vector: `m * v`. So in `a * b` it is b that happens
first. raymath's MatrixMultiply(b, a) is the same. Matrix4(1) changes nothing.

In space x is right, y is up, and a camera looks along -z. For the plane there are matrices of 3 by 3.
*/
Matrix3 :: matrix[3, 3]f32
Matrix4 :: matrix[4, 4]f32

transpose :: intrinsics.transpose

// The sum of the diagonal
trace :: proc "contextless" (m: matrix[$N, N]$T) -> (sum: T) where intrinsics.type_is_float(T) {
	for i in 0 ..< N {
		sum += m[i, i]
	}
	return
}

determinant :: proc "contextless" (m: matrix[$N, N]$T) -> T where intrinsics.type_is_float(T) {
	_, d := eliminate(m)
	return T(d)
}

// What takes back a matrix or a quaternion. A matrix that flattens everything has none: with a scale of 0 it is not
// ok, but one that is flat only up to rounding can pass.
inverse :: proc {
	inverse_matrix,
	inverse_quaternion,
}

inverse_matrix :: proc "contextless" (m: matrix[$N, N]$T) -> (result: matrix[N, N]T, ok: bool) where intrinsics.type_is_float(T) #optional_ok {
	d: f64
	result, d = eliminate(m)
	return result, d != 0
}

// Gauss-Jordan elimination: what turns m into 1, row by row, turns 1 into the inverse. raymath and Primer 6.2.1
// go by cofactors, which is a formula for each size. This is one for all, and picks the largest pivot.
@(private)
eliminate :: proc "contextless" (m: matrix[$N, N]$T) -> (result: matrix[N, N]T, determinant: f64) {
	left, right: [N][N]f64 // rows
	for row in 0 ..< N {
		for column in 0 ..< N {
			left[row][column] = f64(m[row, column])
		}
		right[row][row] = 1
	}
	determinant = 1
	for i in 0 ..< N {
		best := i
		for row in i + 1 ..< N {
			if abs(left[row][i]) > abs(left[best][i]) {
				best = row
			}
		}
		if left[best][i] == 0 {
			return {}, 0
		}
		if best != i {
			left[i], left[best] = left[best], left[i]
			right[i], right[best] = right[best], right[i]
			determinant = -determinant
		}
		by := left[i][i]
		determinant *= by
		left[i] /= by
		right[i] /= by
		for row in 0 ..< N {
			if row != i {
				factor := left[row][i]
				left[row] -= left[i] * factor
				right[row] -= right[i] * factor
			}
		}
	}
	for row in 0 ..< N {
		for column in 0 ..< N {
			result[row, column] = T(right[row][column])
		}
	}
	return
}

// -- Making them: with two numbers for the plane, with three for space --

translation :: proc {
	translation_2,
	translation_3,
}

translation_2 :: proc "contextless" (by: [2]$T) -> matrix[3, 3]T where intrinsics.type_is_float(T) {
	return {
		1, 0, by.x,
		0, 1, by.y,
		0, 0, 1,
	}
}

translation_3 :: proc "contextless" (by: [3]$T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	return {
		1, 0, 0, by.x,
		0, 1, 0, by.y,
		0, 0, 1, by.z,
		0, 0, 0, 1,
	}
}

scaling :: proc {
	scaling_2,
	scaling_3,
}

scaling_2 :: proc "contextless" (by: [2]$T) -> matrix[3, 3]T where intrinsics.type_is_float(T) {
	return {
		by.x, 0, 0,
		0, by.y, 0,
		0, 0, 1,
	}
}

scaling_3 :: proc "contextless" (by: [3]$T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	return {
		by.x, 0, 0, 0,
		0, by.y, 0, 0,
		0, 0, by.z, 0,
		0, 0, 0, 1,
	}
}

// Counterclockwise, as rotate
rotation :: proc {
	rotation_2,
	rotation_axis,
	rotation_quaternion,
}

rotation_2 :: proc "contextless" (angle: $T) -> matrix[3, 3]T where intrinsics.type_is_float(T) {
	s, c := sincos(angle)
	return {
		c, -s, 0,
		s, c, 0,
		0, 0, 1,
	}
}

// Primer 5.1.3
rotation_axis :: proc "contextless" (axis: [3]$T, angle: T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	a := normalize_vector(axis)
	s, c := sincos(angle)
	b := a * (1 - c)
	return {
		a.x * b.x + c, a.x * b.y - a.z * s, a.x * b.z + a.y * s, 0,
		a.y * b.x + a.z * s, a.y * b.y + c, a.y * b.z - a.x * s, 0,
		a.z * b.x - a.y * s, a.z * b.y + a.x * s, a.z * b.z + c, 0,
		0, 0, 0, 1,
	}
}

rotation_x :: proc "contextless" (angle: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	return rotation_axis([3]T{1, 0, 0}, angle)
}

rotation_y :: proc "contextless" (angle: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	return rotation_axis([3]T{0, 1, 0}, angle)
}

rotation_z :: proc "contextless" (angle: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	return rotation_axis([3]T{0, 0, 1}, angle)
}

// Scaled, then turned, then moved
compose :: proc "contextless" (position: Vector3, turn: Quaternion, scale: Vector3) -> Matrix4 {
	return translation_3(position) * rotation_quaternion(turn) * scaling_3(scale)
}

// The way back, for a matrix that compose could have made without a scale of 0. A mirrored one has a scale below 0
// on all axes.
// Gram-Schmidt: Primer 6.3.3
decompose :: proc "contextless" (m: Matrix4) -> (position: Vector3, turn: Quaternion, scale: Vector3) {
	position = m[3].xyz
	axes := [3]Vector3{m[0].xyz, m[1].xyz, m[2].xyz}
	for &axis, i in axes {
		for before in axes[:i] {
			axis -= before * dot(axis, before)
		}
		scale[i] = length(axis)
		axis = normalize_vector(axis)
	}
	if dot(axes[0], cross_3(axes[1], axes[2])) < 0 {
		scale = -scale
		axes = {-axes[0], -axes[1], -axes[2]}
	}
	turn = quaternion_from_axes(axes[0], axes[1], axes[2])
	return
}

// -- Points --

// Where a matrix takes a point. A direction, which is not moved, is `(m * Vector4{x, y, z, 0}).xyz`.
transform :: proc {
	transform_2,
	transform_3,
}

transform_2 :: proc "contextless" (m: matrix[3, 3]$T, p: [2]T) -> [2]T where intrinsics.type_is_float(T) {
	return (m * [3]T{p.x, p.y, 1}).xy
}

transform_3 :: proc "contextless" (m: matrix[4, 4]$T, p: [3]T) -> [3]T where intrinsics.type_is_float(T) {
	return (m * [4]T{p.x, p.y, p.z, 1}).xyz
}

// -- Cameras. What is seen ends up between -1 and 1 on every axis, as in OpenGL. --

// From the world to what a camera at `eye` sees. PBR 3.9.9 has the inverse of it: https://pbr-book.org/4ed
// `up` must not be along the way it looks: straight down, y is no up, and nothing is seen.
look_at :: proc "contextless" (eye, target, up: [3]$T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	z := normalize_vector(eye - target)
	x := normalize_vector(cross_3(up, z))
	y := cross_3(z, x)
	return {
		x.x, x.y, x.z, -dot(x, eye),
		y.x, y.y, y.z, -dot(y, eye),
		z.x, z.y, z.z, -dot(z, eye),
		0, 0, 0, 1,
	}
}

// OpenGL 2.1, 2.11.2, as for orthographic
frustum :: proc "contextless" (left, right, bottom, top, near, far: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	width, height, depth := right - left, top - bottom, far - near
	return {
		2 * near / width, 0, (right + left) / width, 0,
		0, 2 * near / height, (top + bottom) / height, 0,
		0, 0, -(far + near) / depth, -2 * far * near / depth,
		0, 0, -1, 0,
	}
}

// `view` is the angle from the bottom to the top, and `aspect` the width by the height.
perspective :: proc "contextless" (view, aspect, near, far: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	top := near * tan(view / 2)
	return frustum(-top * aspect, top * aspect, -top, top, near, far)
}

// Without perspective, as for a map or a plane game
orthographic :: proc "contextless" (left, right, bottom, top, near, far: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	width, height, depth := right - left, top - bottom, far - near
	return {
		2 / width, 0, 0, -(right + left) / width,
		0, 2 / height, 0, -(top + bottom) / height,
		0, 0, -2 / depth, -(far + near) / depth,
		0, 0, 0, 1,
	}
}

// Where a point of the world ends up. Behind the camera there is no such place.
project_point :: proc "contextless" (p: [3]$T, projection, view: matrix[4, 4]T) -> (seen: [3]T, ok: bool) where intrinsics.type_is_float(T) {
	v := projection * view * [4]T{p.x, p.y, p.z, 1}
	if v.w <= 0 {
		return
	}
	return v.xyz / v.w, true
}

// And back. With z = -1 and z = 1 these are the ends of the line that is under a pointer.
unproject_point :: proc "contextless" (seen: [3]$T, projection, view: matrix[4, 4]T) -> [3]T where intrinsics.type_is_float(T) {
	back := inverse_matrix(projection * view)
	v := back * [4]T{seen.x, seen.y, seen.z, 1}
	return v.xyz / v.w
}
