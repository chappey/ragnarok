#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// A vector is an array, which the language adds and scales by itself.

dot :: proc "contextless" (a, b: [$N]$T) -> (sum: T) where intrinsics.type_is_float(T) {
	for i in 0 ..< N {
		sum += a[i] * b[i]
	}
	return
}

// Of three numbers: at right angles to both. Of two: above 0 if b is counterclockwise from a, with y up.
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

length :: proc "contextless" (v: [$N]$T) -> T where intrinsics.type_is_float(T) {
	return sqrt(dot(v, v))
}

distance :: proc "contextless" (a, b: [$N]$T) -> T where intrinsics.type_is_float(T) {
	return length(b - a)
}

// The same direction with length 1. One without a length stays as it is.
normalize :: proc "contextless" (v: [$N]$T) -> [N]T where intrinsics.type_is_float(T) {
	size := length(v)
	return v / size if size != 0 else v
}

// Turned counterclockwise, with y up
rotate :: proc "contextless" (v: [2]$T, angle: T) -> [2]T where intrinsics.type_is_float(T) {
	s, c := sincos(angle)
	return {v.x * c - v.y * s, v.x * s + v.y * c}
}

// The part of v that goes along another vector, which has a length
project :: proc "contextless" (v, along: [$N]$T) -> [N]T where intrinsics.type_is_float(T) {
	return along * (dot(v, along) / dot(along, along))
}
