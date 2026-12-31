#+vet !unused-procedures
package draw

import "lib:math"

// Gradients along a line or between two circles, as the `shade` of a Paint. Services 18.6 [doc:services/18#18]

GRADIENT_STOPS_MOST :: 256 // our choice: for one gradient

// What is beyond its ends: their color, or the gradient again, every second time backwards
Spread :: enum u8 {
	Pad,
	Reflect,
	Repeat,
}

Gradient :: struct {
	back:      Mat2D, // from pixels to the coordinates of the two ends
	from, to:  [3]f64, // x, y and the radius
	is_radial: bool,
	spread:    Spread,
	count:     int, // at least 1
	color:     u32, // for whoever finds that it is the same everywhere
	parts:     [GRADIENT_STOPS_MOST]f32, // where each stop is, from 0 to 1 and in order
	colors:    [GRADIENT_STOPS_MOST][4]f32, // red, green, blue and alpha, up to 255
}

// Between two stops the numbers of sRGB are mixed. Neighbors are rounded in different ways, as a slow gradient would
// show steps.
gradient_shade :: proc "contextless" (user_ptr: rawptr, x, y: int, colors: []u32) {
	g := (^Gradient)(user_ptr)
	p := mat2d_point(g.back, {f64(x) + 0.5, f64(y) + 0.5}) - g.from.xy
	step := [2]f64{g.back.a, g.back.b}
	way := g.to - g.from
	square := way.x * way.x + way.y * way.y
	a := square - way.z * way.z
	is_round := g.is_radial && square == 0 && way.z != 0 // two circles around one point
	at := 0 // the stop in front of the last pixel
	last := g.count - 1
	for &color, i in colors {
		t: f64
		switch {
		case !g.is_radial: t = (p.x * way.x + p.y * way.y) / square
		case is_round:     t = (math.sqrt(p.x * p.x + p.y * p.y) - g.from.z) / way.z
		case:
			ok: bool
			if t, ok = circle_find(g, a, p.x * way.x + p.y * way.y + g.from.z * way.z, p.x * p.x + p.y * p.y - g.from.z * g.from.z); !ok {
				color = 0
				p += step
				continue
			}
		}
		p += step
		switch g.spread {
		case .Pad:
		case .Repeat:  t -= math.floor(t)
		case .Reflect:
			t -= 2 * math.floor(t / 2)
			t = 2 - t if t > 1 else t
		}
		part := f32(clamp(t, 0, 1)) if t == t else 0 // it is no number if the drawing goes beyond all of them
		for at < last && part >= g.parts[at + 1] {
			at += 1
		}
		for at > 0 && part < g.parts[at] {
			at -= 1
		}
		c := g.colors[at]
		if at < last && part > g.parts[at] {
			c += (g.colors[at + 1] - c) * ((part - g.parts[at]) / (g.parts[at + 1] - g.parts[at]))
		}
		shift := f32(threshold(x + i, y)) / 64
		color = u32(c[3] + 0.5) << 24 | u32(c[0] + shift) << 16 | u32(c[1] + shift) << 8 | u32(c[2] + shift)
	}
}

// The largest t of the circles between the two that go through here. https://www.w3.org/TR/SVG2/pservers.html#RadialGradientNotes
@(private = "file")
circle_find :: proc "contextless" (g: ^Gradient, a, b, c: f64) -> (t: f64, ok: bool) {
	tries: [2]f64
	if abs(a) < 1e-9 {
		if b == 0 {
			return
		}
		tries = c / (2 * b)
	} else {
		root := b * b - a * c
		if root < 0 {
			return
		}
		root = math.sqrt(root)
		tries = {(b + root) / a, (b - root) / a}
		if tries[0] < tries[1] {
			tries = tries.yx
		}
	}
	for one in tries {
		if g.from.z + one * (g.to.z - g.from.z) >= 0 {
			return one, true
		}
	}
	return
}
