#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// -- Splines, for numbers and arrays of them. t goes from 0 to 1. --

// From the first point to the last, pulled by those between. Two points are lerp.
// De Casteljau's algorithm: Primer 13.4.1
bezier :: proc {
	bezier_quadratic,
	bezier_cubic,
}

bezier_quadratic :: proc "contextless" (a, pull, b: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	return lerp(lerp(a, pull, t), lerp(pull, b, t), t)
}

bezier_cubic :: proc "contextless" (a, pull_a, pull_b, b: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	return lerp(bezier_quadratic(a, pull_a, pull_b, t), bezier_quadratic(pull_a, pull_b, b, t), t)
}

// From a to b, leaving and arriving with these speeds. Primer 13.3
hermite :: proc "contextless" (a, speed_a, b, speed_b: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	u := 1 - t
	return a * (u * u * (1 + 2 * t)) + speed_a * (t * u * u) + b * (t * t * (3 - 2 * t)) - speed_b * (t * t * u)
}

// From b to c, so that a row of points gives one smooth curve through all of them.
// Primer 13.9.1, with a tension of 1/2
catmull_rom :: proc "contextless" (a, b, c, d: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	return hermite(b, (c - a) * E(0.5), c, (d - b) * E(0.5), t)
}

// The uniform cubic B-spline. Near b and c: smoother than the others, but through none of the points
b_spline :: proc "contextless" (a, b, c, d: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	u := 1 - t
	return (a * (u * u * u) + b * (4 - 3 * t * t * (1 + u)) + c * (4 - 3 * u * u * (1 + t)) + d * (t * t * t)) / 6
}

// -- Easing: from 0 to 1 while t goes there, but not evenly. The curves are Robert Penner's. --
// http://robertpenner.com/easing/. He has three functions for each, and here two are made from the first.

Ease :: enum {
	Linear,
	Sine,
	Quadratic,
	Cubic,
	Quartic,
	Quintic,
	Exponential,
	Circular,
	Back,    // goes below 0 first
	Elastic, // swings more and more
	Bounce,
}

// Starts slowly
ease_in :: proc "contextless" (ease: Ease, t: $T) -> T where intrinsics.type_is_float(T) {
	if t <= 0 || t >= 1 {
		return clamp(t, 0, 1)
	}
	switch ease {
	case .Linear:      return t
	case .Sine:        return 1 - cos(t * PI / 2)
	case .Quadratic:   return t * t
	case .Cubic:       return t * t * t
	case .Quartic:     return t * t * t * t
	case .Quintic:     return t * t * t * t * t
	case .Exponential: return exp2(10 * (t - 1))
	case .Circular:    return 1 - sqrt(1 - t * t)
	case .Back:        return t * t * (2.70158 * t - 1.70158)
	case .Elastic:     return -exp2(10 * (t - 1)) * sin((t - 1.075) * TAU / 0.3)
	case .Bounce: // four parabolas, of which each is half as wide as the one after it
		u := (1 - t) * 2.75
		top, height: T = 0, 0
		switch {
		case u < 1:   top, height = 0, 0
		case u < 2:   top, height = 1.5, 0.75
		case u < 2.5: top, height = 2.25, 0.9375
		case:         top, height = 2.625, 0.984375
		}
		return 1 - ((u - top) * (u - top) + height)
	}
	return t
}

// Ends slowly
ease_out :: proc "contextless" (ease: Ease, t: $T) -> T where intrinsics.type_is_float(T) {
	return 1 - ease_in(ease, 1 - t)
}

// Both, with half of the way for each
ease_in_out :: proc "contextless" (ease: Ease, t: $T) -> T where intrinsics.type_is_float(T) {
	return ease_in(ease, 2 * t) / 2 if t < 0.5 else 1 - ease_in(ease, 2 - 2 * t) / 2
}
