#+vet !unused-procedures
package lib_math

import "base:intrinsics"

// -- Splines, for numbers and arrays of them. t goes from 0 to 1. --

// Goes from the first point to the last. The points between pull the curve, which does not go through them.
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

// Goes from a to b, with the given derivatives at both ends. Primer 13.3
hermite :: proc "contextless" (a, speed_a, b, speed_b: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	u := 1 - t
	return a * (u * u * (1 + 2 * t)) + speed_a * (t * u * u) + b * (t * t * (3 - 2 * t)) - speed_b * (t * t * u)
}

// Goes from b to c. Called for each four successive points of a list, it gives one smooth curve through them.
// Primer 13.9.1, with a tension of 1/2
catmull_rom :: proc "contextless" (a, b, c, d: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	return hermite(b, (c - a) * E(0.5), c, (d - b) * E(0.5), t)
}

// The uniform cubic B-spline, used as catmull_rom. It is smoother, but only passes near the points.
b_spline :: proc "contextless" (a, b, c, d: $T, t: $E) -> T where intrinsics.type_is_float(E) {
	u := 1 - t
	return (a * (u * u * u) + b * (4 - 3 * t * t * (1 + u)) + c * (4 - 3 * u * u * (1 + t)) + d * (t * t * t)) / 6
}

// -- Easing: maps t from 0 to 1 to an uneven progress from 0 to 1, for animations --
// The curves are Robert Penner's: http://robertpenner.com/easing/. ease_out and ease_in_out are derived from ease_in.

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
	Elastic, // oscillates with growing amplitude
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

// ease_in for the first half, ease_out for the second
ease_in_out :: proc "contextless" (ease: Ease, t: $T) -> T where intrinsics.type_is_float(T) {
	return ease_in(ease, 2 * t) / 2 if t < 0.5 else 1 - ease_in(ease, 2 - 2 * t) / 2
}
