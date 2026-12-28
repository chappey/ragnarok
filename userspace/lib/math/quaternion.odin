#+vet !unused-procedures
package lib_math

// A quaternion of length 1 is a rotation in space. The operators are built in: `a * b` rotates by b first, then by a.
// abs(q) is the length, conj(q) the opposite rotation, and Quaternion(1) no rotation.
Quaternion :: quaternion128

// The four numbers as a vector: x, y, z, w
@(private)
as_vector :: proc "contextless" (q: Quaternion) -> Vector4 {
	return transmute(Vector4)q
}

@(private)
as_quaternion :: proc "contextless" (v: Vector4) -> Quaternion {
	return transmute(Quaternion)v
}

normalize_quaternion :: proc "contextless" (q: Quaternion) -> Quaternion {
	return as_quaternion(normalize_vector(as_vector(q)))
}

// The length must not be 0. For length 1, conj(q) is the same and faster.
inverse_quaternion :: proc "contextless" (q: Quaternion) -> Quaternion {
	return as_quaternion(as_vector(conj(q)) / length_squared(as_vector(q)))
}

// Whether two quaternions are nearly the same rotation. q and -q are the same.
is_close_quaternion :: proc "contextless" (a, b: Quaternion, tolerance: f32 = 1e-6) -> bool {
	return is_close_array(as_vector(a), as_vector(b), tolerance) || is_close_array(as_vector(a), -as_vector(b), tolerance)
}

// q * v * conj(q), as in Primer 8.5.7, simplified to two cross products
rotate_quaternion :: proc "contextless" (v: Vector3, q: Quaternion) -> Vector3 {
	axis := as_vector(q).xyz
	aside := cross_3(axis, v) * 2
	return v + aside * real(q) + cross_3(axis, aside)
}

rotation_quaternion :: proc "contextless" (q: Quaternion) -> Matrix4 {
	x, y, z := rotate_quaternion({1, 0, 0}, q), rotate_quaternion({0, 1, 0}, q), rotate_quaternion({0, 0, 1}, q)
	return {
		x.x, y.x, z.x, 0,
		x.y, y.y, z.y, 0,
		x.z, y.z, z.z, 0,
		0, 0, 0, 1,
	}
}

// -- Conversion --

// Primer 8.5.2
quaternion_from_axis :: proc "contextless" (axis: Vector3, angle: f32) -> Quaternion {
	s, c := sincos(angle / 2)
	v := normalize_vector(axis) * s
	return quaternion(w = c, x = v.x, y = v.y, z = v.z)
}

// The angle is from 0 to TAU. For no rotation, the axis is x.
quaternion_to_axis :: proc "contextless" (q: Quaternion) -> (axis: Vector3, angle: f32) {
	v := as_vector(q)
	size := length(v.xyz)
	if size == 0 {
		return {1, 0, 0}, 0
	}
	return v.xyz / size, 2 * atan2(size, v.w)
}

// Rotates about the fixed x axis first, then y, then z. The Primer uses another order.
quaternion_from_euler :: proc "contextless" (angles: Vector3) -> Quaternion {
	x := quaternion_from_axis({1, 0, 0}, angles.x)
	y := quaternion_from_axis({0, 1, 0}, angles.y)
	z := quaternion_from_axis({0, 0, 1}, angles.z)
	return z * y * x
}

// The inverse of quaternion_from_euler. In gimbal lock, with y at a quarter turn, z is 0 and x has the whole rotation.
quaternion_to_euler :: proc "contextless" (q: Quaternion) -> Vector3 {
	v := as_vector(q)
	up := 2 * (v.w * v.y - v.z * v.x)
	if abs(up) > 0.9999995 {
		return {angle_difference(0, 2 * atan2(v.x, v.w)), copy_sign(PI / 2, up), 0}
	}
	return {
		atan2(2 * (v.w * v.x + v.y * v.z), 1 - 2 * (v.x * v.x + v.y * v.y)),
		asin(up),
		atan2(2 * (v.w * v.z + v.x * v.y), 1 - 2 * (v.y * v.y + v.z * v.z)),
	}
}

// The shortest rotation from one direction to another. The vectors can have any length. If one is 0, no rotation
quaternion_between :: proc "contextless" (from, to: Vector3) -> Quaternion {
	a, b := normalize_vector(from), normalize_vector(to)
	w := 1 + dot(a, b)
	if w <= 1e-6 { // opposite directions: half a turn about any perpendicular axis
		return quaternion_from_axis(perpendicular_3(a), PI)
	}
	v := cross_3(a, b)
	return normalize_quaternion(quaternion(w = w, x = v.x, y = v.y, z = v.z))
}

// The matrix must be a pure rotation. For one with scaling, use decompose.
quaternion_from_matrix :: proc "contextless" (m: Matrix4) -> Quaternion {
	return quaternion_from_axes(m[0].xyz, m[1].xyz, m[2].xyz)
}

// The rotation that maps the x, y and z axes to these three, which must be orthonormal and right-handed. Primer 8.7.4, but
// this normalizes a row of its table 8.2 instead of dividing by the largest component, and prefers w if it is large enough.
quaternion_from_axes :: proc "contextless" (x, y, z: Vector3) -> Quaternion {
	v: Vector4
	switch {
	case x.x + y.y + z.z > 0:
		v = {y.z - z.y, z.x - x.z, x.y - y.x, 1 + x.x + y.y + z.z}
	case x.x >= y.y && x.x >= z.z:
		v = {1 + x.x - y.y - z.z, x.y + y.x, z.x + x.z, y.z - z.y}
	case y.y >= z.z:
		v = {x.y + y.x, 1 + y.y - x.x - z.z, y.z + z.y, z.x - x.z}
	case:
		v = {z.x + x.z, y.z + z.y, 1 + z.z - x.x - y.y, x.y - y.x}
	}
	return as_quaternion(normalize_vector(v))
}

// -- Interpolation between two rotations, the shorter way --

// Normalized lerp: cheap, but rotates a little faster around t = 0.5
nlerp :: proc "contextless" (a, b: Quaternion, t: f32) -> Quaternion {
	from, to := as_vector(a), as_vector(b)
	return as_quaternion(normalize_vector(lerp(from, -to if dot(from, to) < 0 else to, t)))
}

// Spherical lerp: rotates at a constant speed. Shoemake 1985, Animating rotation with quaternion curves; Primer
// 8.5.12
slerp :: proc "contextless" (a, b: Quaternion, t: f32) -> Quaternion {
	from, to := as_vector(a), as_vector(b)
	along := dot(from, to)
	if along < 0 {
		to, along = -to, -along
	}
	if along > 0.9995 { // sin(angle) below would be close to 0, and nlerp is as good
		return nlerp(a, b, t)
	}
	angle := acos(along)
	return as_quaternion((from * sin((1 - t) * angle) + to * sin(t * angle)) / sin(angle))
}
