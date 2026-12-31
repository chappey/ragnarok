#+vet !unused-procedures
package gpu

import "base:intrinsics"
import "lib:math"

// The names that 3D code goes by, for what lib:math has already. x is right, y is up, a camera looks along -z, and what
// is seen ends up between -w and w (Services 29.6 [doc:services/29#29]).

Vec2 :: math.Vector2
Vec3 :: math.Vector3
Vec4 :: math.Vector4
Mat4 :: math.Matrix4
Quat :: math.Quaternion

@(private)
Four :: #simd[4]f32

perspective :: proc "contextless" (view, aspect, near, far: f32) -> Mat4 {
	return math.perspective(view, aspect, near, far)
}

orthographic :: proc "contextless" (left, right, bottom, top, near, far: f32) -> Mat4 {
	return math.orthographic(left, right, bottom, top, near, far)
}

look_at :: proc "contextless" (eye, target, up: Vec3) -> Mat4 {
	return math.look_at(eye, target, up)
}

translate :: proc "contextless" (by: Vec3) -> Mat4 {
	return math.translation(by)
}

rotate :: proc {
	rotate_axis,
	rotate_quat,
}

rotate_axis :: proc "contextless" (axis: Vec3, angle: f32) -> Mat4 {
	return math.rotation_axis(axis, angle)
}

rotate_quat :: proc "contextless" (turn: Quat) -> Mat4 {
	return math.rotation_quaternion(turn)
}

scale :: proc "contextless" (by: Vec3) -> Mat4 {
	return math.scaling(by)
}

// Takes normals along with a model that is stretched: the inverse of the transpose. Primer 6.1.5 has the inverse, and
// https://www.pbr-book.org/4ed/Geometry_and_Transformations/Applying_Transformations#Normals why. A model that is flat has
// none, and its normals go as its points do.
normal_matrix :: proc "contextless" (model: Mat4) -> Mat4 {
	m := model
	m[3] = {0, 0, 0, 1}
	back, ok := math.inverse_matrix(m)
	return intrinsics.transpose(back) if ok else m
}

// The six planes around what a camera sees, for math.frustum_touches_box
frustum_planes :: proc "contextless" (view_projection: Mat4) -> [6]math.Plane {
	return math.frustum_planes(view_projection)
}

@(private)
four :: #force_inline proc "contextless" (v: Vec3, w: f32 = 0) -> Four {
	return {v.x, v.y, v.z, w}
}

@(private)
splat :: #force_inline proc "contextless" (x: f32) -> Four {
	return {x, x, x, x}
}

@(private)
Four_By_Four :: [4]Four

// The columns of a matrix
@(private)
columns_of :: proc "contextless" (m: Mat4) -> (columns: Four_By_Four) {
	for i in 0 ..< 4 {
		columns[i] = {m[0, i], m[1, i], m[2, i], m[3, i]}
	}
	return
}

// Four numbers at once: in an emulator, one instruction for four costs little more than one for one.
@(private)
point_transform :: #force_inline proc "contextless" (m: ^Four_By_Four, p: Vec3) -> Four {
	return m[0] * splat(p.x) + m[1] * splat(p.y) + m[2] * splat(p.z) + m[3]
}

@(private)
direction_transform :: #force_inline proc "contextless" (m: ^Four_By_Four, d: Vec3) -> Four {
	return m[0] * splat(d.x) + m[1] * splat(d.y) + m[2] * splat(d.z)
}

@(private)
root :: #force_inline proc "contextless" (x: f32) -> f32 {
	return intrinsics.sqrt(x)
}

@(private)
dot3 :: #force_inline proc "contextless" (a, b: Vec3) -> f32 {
	return a.x * b.x + a.y * b.y + a.z * b.z
}

@(private)
unit :: #force_inline proc "contextless" (v: Vec3) -> Vec3 {
	size := dot3(v, v)
	return v * (1 / root(size)) if size > 1e-20 else {0, 1, 0}
}

@(private)
clamp01 :: #force_inline proc "contextless" (x: f32) -> f32 {
	return min(max(x, 0), 1)
}

// Whether a number is one, and not too large to go on with. Files can have any.
@(private)
is_sane :: proc "contextless" (v: Vec3) -> bool {
	return abs(v.x) < SANE_MOST && abs(v.y) < SANE_MOST && abs(v.z) < SANE_MOST // false for NaN as well
}

@(private)
SANE_MOST :: 1e9 // our choice
