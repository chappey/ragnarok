#+vet !unused-procedures
package draw

import "base:intrinsics"

// Runs of pixels in a row, which all of the larger shapes come down to. Those that mix take four at a time, and give exactly
// what one after the other would.

@(private)
Four :: #simd[4]u32 // pixels

@(private)
Halves :: #simd[8]u16 // two channels of each

@(private)
four_load :: #force_inline proc "contextless" (from: [^]u32) -> Four {
	return intrinsics.unaligned_load((^Four)(from))
}

@(private)
four_store :: #force_inline proc "contextless" (to: [^]u32, four: Four) {
	intrinsics.unaligned_store((^Four)(to), four)
}

// The compiler makes the best of this one by itself: writing it out four at a time was slower for short runs.
@(private)
run_fill :: #force_inline proc "contextless" (to: [^]u32, count: int, color: u32) {
	for &pixel in to[:count] {
		pixel = color
	}
}

// blend_plain for four at once. `part` is of 255, for each its own.
@(private)
four_blend :: #force_inline proc "contextless" (a, b, part: Four) -> Four {
	RED_BLUE :: 0xFF00FF
	p := part + intrinsics.simd_shr(part, Four(7))
	of_b := transmute(Halves)(p | intrinsics.simd_shl(p, Four(16)))
	of_a := Halves(256) - of_b
	mixed :: #force_inline proc "contextless" (a, b: Four, of_a, of_b: Halves) -> Four {
		return transmute(Four)(transmute(Halves)a * of_a + transmute(Halves)b * of_b + Halves(0x80))
	}
	red_blue := mixed(a & Four(RED_BLUE), b & Four(RED_BLUE), of_a, of_b)
	green := mixed(intrinsics.simd_shr(a, Four(8)) & Four(0xFF), intrinsics.simd_shr(b, Four(8)) & Four(0xFF), of_a, of_b)
	return intrinsics.simd_shr(red_blue, Four(8)) & Four(RED_BLUE) | green & Four(0x00FF00)
}

// The same color and part for all of them.
@(private)
run_blend :: proc "contextless" (to: [^]u32, count: int, color, part: u32) {
	i := 0
	for ; i + 4 <= count; i += 4 {
		four_store(to[i:], four_blend(four_load(to[i:]), Four(color), Four(part)))
	}
	for ; i < count; i += 1 {
		to[i] = blend_plain(to[i], color, part)
	}
}

// Colors that say in their top byte how much they hide. Most pictures hide all or nothing in most places.
@(private)
run_glass :: proc "contextless" (to, from: [^]u32, count: int) {
	i := 0
	for ; i + 4 <= count; i += 4 {
		all, some := from[i] & from[i + 1] & from[i + 2] & from[i + 3], from[i] | from[i + 1] | from[i + 2] | from[i + 3]
		colors := four_load(from[i:])
		switch {
		case all >= 0xFF000000: four_store(to[i:], colors & Four(0xFFFFFF))
		case some >> 24 == 0:   four_store(to[i:], four_load(to[i:]) & Four(0xFFFFFF))
		case:                   four_store(to[i:], four_blend(four_load(to[i:]), colors, intrinsics.simd_shr(colors, Four(24))))
		}
	}
	for ; i < count; i += 1 {
		to[i] = blend_plain(to[i], from[i], from[i] >> 24)
	}
}
