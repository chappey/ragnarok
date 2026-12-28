#+vet !unused-procedures
package lib_math

import "base:intrinsics"

/*
Transformation matrices, 3 by 3 for the plane and 4 by 4 for space. Vectors are columns, `m * v`, so `a * b` applies b first.
raymath writes that as MatrixMultiply(b, a). The operators are built in, and Matrix4(1) is the identity.

In space x points right, y up, and a camera looks along -z.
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

// For a matrix, not ok if it is singular, as with a scale of 0. Rounding can hide that: then the result is ok, but has huge
// numbers.
inverse :: proc {
	inverse_matrix,
	inverse_quaternion,
}

inverse_matrix :: proc "contextless" (m: matrix[$N, N]$T) -> (result: matrix[N, N]T, ok: bool) where intrinsics.type_is_float(T) #optional_ok {
	d: f64
	result, d = eliminate(m)
	return result, d != 0
}

// Gauss-Jordan elimination with partial pivoting: the row operations that turn m into the identity turn the identity into
// the inverse. Unlike the cofactors of raymath and Primer 6.2.1, one procedure works for all sizes.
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

// -- Constructors: a vector of two makes a matrix for the plane, one of three for space --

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

// Counterclockwise, in the same sense as rotate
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

// Scales first, then rotates, then translates.
compose :: proc "contextless" (position: Vector3, turn: Quaternion, scale: Vector3) -> Matrix4 {
	return translation_3(position) * rotation_quaternion(turn) * scaling_3(scale)
}

// The inverse of compose, for a matrix without shear or a scale of 0. If the matrix mirrors, all three scales are negative.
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

// Applies a matrix to a point. For a direction, which ignores the translation, use `(m * Vector4{x, y, z, 0}).xyz`.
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

// -- Cameras. As in OpenGL, visible points end up between -1 and 1 on every axis. --

// Transforms world coordinates to those of a camera at `eye`. `up` must not be parallel to the view direction, so it cannot
// be the y axis for a camera that looks straight down. PBR 3.9.9 has the inverse matrix: https://pbr-book.org/4ed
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

// glFrustum: OpenGL 2.1, 2.11.2
frustum :: proc "contextless" (left, right, bottom, top, near, far: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	width, height, depth := right - left, top - bottom, far - near
	return {
		2 * near / width, 0, (right + left) / width, 0,
		0, 2 * near / height, (top + bottom) / height, 0,
		0, 0, -(far + near) / depth, -2 * far * near / depth,
		0, 0, -1, 0,
	}
}

// `view` is the vertical field of view, and `aspect` is width / height.
perspective :: proc "contextless" (view, aspect, near, far: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	top := near * tan(view / 2)
	return frustum(-top * aspect, top * aspect, -top, top, near, far)
}

// Without perspective, for maps and 2D games. glOrtho: OpenGL 2.1, 2.11.2
orthographic :: proc "contextless" (left, right, bottom, top, near, far: $T) -> matrix[4, 4]T where intrinsics.type_is_float(T) {
	width, height, depth := right - left, top - bottom, far - near
	return {
		2 / width, 0, 0, -(right + left) / width,
		0, 2 / height, 0, -(top + bottom) / height,
		0, 0, -2 / depth, -(far + near) / depth,
		0, 0, 0, 1,
	}
}

// Converts a point of the world to screen coordinates from -1 to 1. Not ok if it is behind the camera.
project_point :: proc "contextless" (p: [3]$T, projection, view: matrix[4, 4]T) -> (seen: [3]T, ok: bool) where intrinsics.type_is_float(T) {
	v := projection * view * [4]T{p.x, p.y, p.z, 1}
	if v.w <= 0 {
		return
	}
	return v.xyz / v.w, true
}

// The inverse of project_point. To find what is under the mouse, cast a ray from the result for z = -1 to that for z = 1.
unproject_point :: proc "contextless" (seen: [3]$T, projection, view: matrix[4, 4]T) -> [3]T where intrinsics.type_is_float(T) {
	back := inverse_matrix(projection * view)
	v := back * [4]T{seen.x, seen.y, seen.z, 1}
	return v.xyz / v.w
}
