package gift

import "lib:math"

// Who stands where at which bar, where the camera is, and what color the world has.

Camera :: struct {
	eye, target: Vector3,
	focal:       f32, // widths of the picture
}

g_seconds_now: f32
g_orbit: struct { // once the piece has ended, the camera is the user's
	yaw, pitch, away: f32,
	touched: f32, // the second at which it was used last
	held:    bool,
}
g_hunt_from: f32 = -100 // the bar at which the hunt was called, as is the next one
g_fire_from: f32 = 1e9
g_growth: f32
g_named: int = -1 // the file under the pointer

part :: proc "contextless" (bar, from, to: f32) -> f32 {
	return clamp((bar - from) / (to - from), 0, 1)
}

ease :: proc "contextless" (t: f32) -> f32 {
	return t * t * (3 - 2 * t)
}

mix :: proc "contextless" (a, b: Vector3, t: f32) -> Vector3 {
	return a + (b - a) * t
}

// Up, and down again
there :: proc "contextless" (bar, from, to: f32, slope: f32 = 0.4) -> f32 {
	return ease(min(part(bar, from, from + slope), 1 - part(bar, to - slope, to)))
}

around :: proc "contextless" (angle, away, high: f32) -> Vector3 {
	s, c := math.sincos(angle)
	return {s * away, high, c * away}
}

SUN :: Vector3{0.02, 0.135, -1}

@(private="file")
Moment :: struct {
	bar: f32,
	using weather: Weather,
}

@(private="file", rodata)
g_moments := [?]Moment {
	{0, {{0.012, 0.014, 0.030}, {0.014, 0.018, 0.040}, {0.020, 0.028, 0.060}, SUN, {0, 0, 0}, {0.010, 0.012, 0.03}, {0, 0, 0.01}, 0.004, 0, 0.045, 0, 0.10, 0, 0, 0, {0.01, 0.01, 0.02}}},
	{5, {{0.020, 0.025, 0.060}, {0.03, 0.035, 0.08}, {0.09, 0.08, 0.14}, SUN, {0.05, 0.03, 0.03}, {0.02, 0.03, 0.07}, {0.01, 0.01, 0.02}, 0.004, 0, 0.045, 0, 0.2, 0, 0.6, 0, {0.01, 0.012, 0.03}}},
	{8.5, {{0.05, 0.08, 0.22}, {0.24, 0.17, 0.36}, {0.82, 0.42, 0.32}, SUN, {0.95, 0.46, 0.26}, {0.10, 0.13, 0.30}, {0.05, 0.05, 0.10}, 0.0034, {1.0, 0.84, 0.55}, 0.050, {0.62, 0.30, 0.14}, 0.12, 0, 0.8, 0, {0.012, 0.016, 0.04}}},
	{17, {{0.04, 0.06, 0.20}, {0.24, 0.14, 0.32}, {0.86, 0.38, 0.24}, SUN, {1.0, 0.42, 0.20}, {0.08, 0.10, 0.24}, {0.05, 0.04, 0.08}, 0.0034, {1.0, 0.78, 0.45}, 0.050, {0.66, 0.28, 0.11}, 0.3, 0, 0.7, 0, {0.012, 0.014, 0.035}}},
	{21, {{0.015, 0.022, 0.09}, {0.09, 0.06, 0.20}, {0.55, 0.20, 0.20}, SUN, {0.55, 0.20, 0.12}, {0.04, 0.05, 0.14}, {0.02, 0.02, 0.05}, 0.0034, {1.0, 0.66, 0.34}, 0.050, {0.55, 0.20, 0.08}, 0.9, 0, 0.3, 0, {0.008, 0.01, 0.03}}},
	{26, {{0.012, 0.014, 0.06}, {0.09, 0.03, 0.10}, {0.48, 0.12, 0.10}, SUN, {0.40, 0.12, 0.07}, {0.02, 0.025, 0.07}, {0.01, 0.01, 0.03}, 0.0034, {1.0, 0.60, 0.28}, 0.050, {0.60, 0.20, 0.07}, 1, 0, 0.1, 0, {0.006, 0.006, 0.02}}},
	{27.8, {{0.004, 0.004, 0.018}, {0.012, 0.008, 0.028}, {0.09, 0.02, 0.03}, SUN, {0.02, 0.005, 0.004}, {0.004, 0.005, 0.016}, {0, 0, 0.004}, 0.0034, {1.0, 0.72, 0.42}, 0.050, {0.42, 0.12, 0.05}, 1, 0, 0, 0, {0.004, 0.004, 0.012}}},
	{28.6, {{0.003, 0.005, 0.020}, {0.008, 0.012, 0.034}, {0.018, 0.028, 0.062}, SUN, {0, 0, 0}, {0.012, 0.018, 0.045}, {0, 0, 0.006}, 0.0034, 0, 0.050, 0, 0.85, 0, 0, 0, {0.003, 0.004, 0.010}}},
	{33, {{0.002, 0.004, 0.014}, {0.006, 0.010, 0.026}, {0.014, 0.022, 0.050}, {-0.5, 0.6, 0.6}, {0.020, 0.028, 0.050}, {0.010, 0.014, 0.032}, {0, 0, 0.006}, 0.0034, 0, 0.050, 0, 0.7, 0, 0.35, 0.05, {0.004, 0.006, 0.014}}},
	{43.7, {{0.004, 0.008, 0.030}, {0.010, 0.020, 0.050}, {0.022, 0.044, 0.078}, {-0.5, 0.6, 0.6}, {0.040, 0.055, 0.090}, {0.016, 0.024, 0.050}, {0, 0, 0.01}, 0.0030, 0, 0.050, 0, 0.8, 0, 0.35, 0.50, {0.004, 0.008, 0.018}}},
	{44.2, {{0.008, 0.018, 0.058}, {0.014, 0.036, 0.074}, {0.030, 0.082, 0.110}, {-0.5, 0.6, 0.6}, {0.050, 0.090, 0.110}, {0.022, 0.050, 0.070}, {0, 0.01, 0.02}, 0.0026, 0, 0.050, 0, 1, 1, 0.25, 1.35, {0.004, 0.012, 0.022}}},
	{59.4, {{0.008, 0.018, 0.058}, {0.014, 0.036, 0.074}, {0.030, 0.082, 0.110}, {-0.5, 0.6, 0.6}, {0.050, 0.090, 0.110}, {0.022, 0.050, 0.070}, {0, 0.01, 0.02}, 0.0026, 0, 0.050, 0, 1, 1, 0.25, 1.35, {0.004, 0.012, 0.022}}},
	{60, {{0.008, 0.016, 0.060}, {0.022, 0.034, 0.090}, {0.090, 0.080, 0.140}, {0.12, -0.10, -1}, {0.05, 0.05, 0.07}, {0.022, 0.044, 0.080}, {0, 0.01, 0.02}, 0.0026, {1.0, 0.72, 0.42}, 0.050, {0.25, 0.10, 0.05}, 0.9, 0.75, 0.2, 1.20, {0.006, 0.012, 0.024}}},
	{65, {{0.030, 0.050, 0.170}, {0.150, 0.110, 0.260}, {0.720, 0.360, 0.260}, {0.12, 0.10, -1}, {0.85, 0.42, 0.22}, {0.07, 0.09, 0.20}, {0.03, 0.03, 0.06}, 0.0030, {1.0, 0.86, 0.60}, 0.050, {0.62, 0.32, 0.14}, 0.35, 0.10, 0.4, 0.75, {0.010, 0.014, 0.035}}},
	{73, {{0.050, 0.090, 0.250}, {0.230, 0.190, 0.360}, {0.840, 0.520, 0.340}, {0.12, 0.17, -1}, {1.05, 0.62, 0.34}, {0.10, 0.13, 0.26}, {0.05, 0.05, 0.08}, 0.0030, {1.0, 0.92, 0.74}, 0.050, {0.60, 0.36, 0.18}, 0.12, 0, 0.5, 0.60, {0.012, 0.018, 0.042}}},
	{80, {{0.050, 0.090, 0.250}, {0.230, 0.190, 0.360}, {0.840, 0.520, 0.340}, {0.12, 0.17, -1}, {1.05, 0.62, 0.34}, {0.10, 0.13, 0.26}, {0.05, 0.05, 0.08}, 0.0030, {1.0, 0.92, 0.74}, 0.050, {0.60, 0.36, 0.18}, 0.12, 0, 0.5, 0.60, {0.012, 0.018, 0.042}}},
	{88, {{0.008, 0.018, 0.058}, {0.014, 0.036, 0.074}, {0.030, 0.082, 0.110}, {0.12, 0.02, -1}, {0.050, 0.090, 0.110}, {0.022, 0.050, 0.070}, {0, 0.01, 0.02}, 0.0026, 0, 0.050, 0, 1, 1, 0.35, 1.35, {0.004, 0.012, 0.022}}},
}

weather_at :: proc "contextless" (bar: f32) -> (w: Weather) {
	i := 0
	for i + 1 < len(g_moments) && g_moments[i + 1].bar <= bar {
		i += 1
	}
	if i + 1 == len(g_moments) {
		w = g_moments[i].weather
	} else {
		FLOATS :: size_of(Weather) / size_of(f32)
		t := part(bar, g_moments[i].bar, g_moments[i + 1].bar)
		a, b := transmute([FLOATS]f32)g_moments[i].weather, transmute([FLOATS]f32)g_moments[i + 1].weather
		for &x, k in a {
			x += (b[k] - x) * t
		}
		w = transmute(Weather)a
	}
	w.to_sun = math.normalize(w.to_sun)
	return
}

// -- Who is where --

raven_place :: proc "contextless" (bar: f32) -> Vector3 {
	z := 440 - 29.0 * (bar - FLIGHT) + 14 * (1 - ease(part(bar, FLIGHT, FLIGHT + 1.6))) - 14
	t := bar * BAR
	return {fjord_middle(z) * 0.85 + 3 * math.sin(t * 0.43), 8 + 2.0 * math.sin(t * 0.61) + 7 * ease(part(bar, 17, 20)), z}
}

SPARK_LANDS :: f32(GROWTH)

spark_place :: proc "contextless" (bar: f32) -> Vector3 {
	t := part(bar, 29.4, SPARK_LANDS)
	fall := t * t * (1.6 - 0.6 * t)
	sway := (1 - t) * 5
	return {sway * math.sin(t * 9), 62 * (1 - fall) + 1.0, sway * math.cos(t * 7)}
}

// How far from the tree the water is open, in every direction. The camera of the user stays within it, so that it never
// ends up inside a mountain.
WAYS :: 64
g_open: [WAYS]f32

open_measure :: proc "contextless" () {
	reach, least: [WAYS]f32
	for &r, i in reach {
		for r = 27; r < 190; r += 3 {
			at := around(f32(i) * math.TAU / WAYS, r, 0)
			if ground_height(at.x, at.z) > WATER + 2.5 {
				break
			}
		}
	}
	// The least of the neighbors, and then their mean: it changes slowly, and is never more than what is open.
	NEAR :: 3
	for i in 0 ..< WAYS {
		least[i] = 190
		for k in -NEAR ..= NEAR {
			least[i] = min(least[i], reach[(i + k) & (WAYS - 1)])
		}
	}
	for i in 0 ..< WAYS {
		for k in -NEAR ..= NEAR {
			g_open[i] += (least[(i + k) & (WAYS - 1)] - 7) / (2 * NEAR + 1)
		}
	}
}

// How far the camera of the user can be, and is
orbit_away :: proc "contextless" () -> f32 {
	turn := g_orbit.yaw * WAYS / math.TAU
	whole := math.floor(turn)
	i := int(whole)
	open := math.lerp(g_open[i & (WAYS - 1)], g_open[(i + 1) & (WAYS - 1)], turn - whole)
	return min(g_orbit.away, open / max(math.cos(g_orbit.pitch), 0.2))
}

camera_at :: proc "contextless" (bar: f32) -> (c: Camera) {
	c.focal = 0.9
	t := bar * BAR
	switch {
	case bar < FLIGHT:
		away := ease(part(bar, 4.6, 8)) * part(bar, 4.6, 8)
		z := CODE_AT.z + 41 - 2.5 * part(bar, 0, 5) - (CODE_AT.z + 38.5 - 440) * away
		c.eye = {math.lerp(CODE_AT.x, fjord_middle(440), away), math.lerp(CODE_AT.y, f32(5), away), z}
		c.target = c.eye + {0.10 * away, 0.05 * away, -10}
	case bar < 11:
		z := 440 - 29.0 * (bar - FLIGHT)
		c.eye = {fjord_middle(z), 5 + 1.0 * math.sin(t * 0.5), z}
		c.target = {fjord_middle(z - 60) * 0.8 + 1, 8.5, z - 60}
	case bar < 14:
		r := raven_place(bar)
		k := ease(part(bar, 11, 14))
		c.eye = r + around(0.45 - 0.95 * k, 6.2, -1.7 + 0.5 * k)
		c.target = r + {0, 0.9, -2.5}
	case bar < 17:
		r := raven_place(bar)
		k := part(bar, 14, 17) // it comes towards us
		c.eye = r + {4.5 - 9 * k, -1.8 + 3.0 * k, -11 + 3 * k}
		c.target = r + {0.5, 1.4, 10}
	case bar < WOLF:
		r := raven_place(bar)
		k := part(bar, 17, 20)
		c.eye = r + {3.0 - 4 * k, -0.5, 12 + 4 * k}
		c.target = r + {-1, 4.0 + 4 * ease(k), -34}
	case bar < 22:
		k := part(bar, 20, 22)
		c.eye = {-18 + 5 * k, 3.5, 74 - 5 * k}
		c.target = {-24 + 26 * ease(k), 58 + 2 * k, -160}
		c.focal = 0.72
	case bar < 24:
		w, _, _ := wolf_place(bar)
		k := part(bar, 22, 24)
		c.eye = w + Vector3{44 + 40 * k, -44 + 8 * k, 108 - 20 * k}
		c.target = w + Vector3{12, 32, 0}
		c.focal = 0.85
	case bar < DARK:
		c.eye = {0, 9, 60}
		near := bar >= 26
		c.focal = 1.75 + 0.35 * part(bar, 24, 26) if !near else 2.8 + 0.5 * part(bar, 26, 28)
		sun := math.normalize(SUN)
		c.target = c.eye + sun * 100 + {(-5 if !near else 0), (4.2 if !near else 1.5), 0}
	case bar < GROWTH:
		k := ease(part(bar, 28, 32))
		c.eye = {13 - 3 * k, 5.5 - 1.5 * k, 46 - 16 * k}
		s := spark_place(bar)
		c.target = {s.x * 0.4, max(s.y - 5, 5), 0}
	case bar < 34:
		k := part(bar, 32, 34)
		c.eye = around(0.32 + 0.35 * k, 29 - 6 * k, 8 - 2 * k)
		c.target = {0, 0.5 + 2 * k, 0}
	case bar < 37:
		k := part(bar, 34, 37)
		c.eye = around(1.9 + 1.0 * k, 20 + 9 * k, 5 + 13 * k)
		c.target = {0, 3 + 13 * k, 0}
	case bar < 41:
		k := part(bar, 37, 41)
		c.eye = around(-0.6 + 2.1 * k, 43 - 3 * k, 13 + 25 * k)
		c.target = {0, 15 + 22 * k, 0}
	case bar < REVEAL:
		k := part(bar, 41, 44)
		c.eye = around(1.0 + 4.4 * k * k, 48 - 32 * ease(k), 26 + 36 * ease(k))
		c.target = {0, 35 + 26 * ease(k), 0}
	case bar < 48:
		k := part(bar, 44, 48)
		k = 1 - (1 - k) * (1 - k) * (1 - k) * (1 - k)
		c.eye = around(5.4 + (math.TAU - 5.4 + 0.10) * k, 14 + 142 * k, 63 - 57 * k)
		c.focal = 0.9 - 0.22 * k
		c.target = {0, 65.5 - 0.216 / c.focal * (14 + 142 * k), 0} // what is on top of the tree stays in sight
	case bar < 52:
		k := part(bar, 48, 52)
		c.eye = {40 - 30 * ease(k), 2.6, 130 - 20 * k}
		c.target = {0, 14 + 7 * k, 0}
		c.focal = 0.55
	case bar < 56:
		k := part(bar, 52, 56)
		c.eye = around(0.5 + 2.6 * k, 33 - 5 * ease(k), 9 + 35 * k)
		c.target = {0, 11 + 30 * k, 0}
	case bar < DAWN:
		k := part(bar, 56, 60)
		c.eye = {16 - 24 * k, 4, 144}
		c.target = {0, 43, 0}
		c.focal = 0.60
	case bar < 64:
		k := part(bar, 60, 64)
		c.eye = {26 - 14 * ease(k), 4 + 3 * k, 128 + 6 * k}
		c.target = {7, 24, 0}
		c.focal = 0.68
	case bar < 68:
		k := part(bar, 64, 68)
		c.eye = around(0.9 - 1.5 * k, 30, 12 + 12 * k)
		c.target = {0, 15 + 12 * k, 0}
	case bar < 72:
		k := part(bar, 68, 72)
		c.eye = around(-0.42 + 0.7 * k, 98 + 14 * k, 66 - 18 * k)
		c.target = {2, 33, -20}
		c.focal = 0.72
	case bar < REST:
		k := part(bar, 72, 76)
		c.eye = {4 - 4 * k, 6, 138 + 3 * k}
		c.target = {25, 25, 0}
		c.focal = 0.68
	case:
		s, u := math.sincos(g_orbit.pitch)
		away := orbit_away()
		c.eye = around(g_orbit.yaw, u * away, s * away)
		c.target = {0, 33 * clamp(away / 90, 0.52, 0.95), 0}
		c.eye.y += c.target.y
		// It begins where the piece has left it.
		k := ease(part(bar, REST, REST + 1.5))
		c.eye, c.target = mix({0, 6, 141}, c.eye, k), mix({25, 25, 0}, c.target, k)
		c.focal = math.lerp(f32(0.68), clamp(away * 0.0060, 0.46, 0.72), k) // the whole tree, where there is room
	}
	// A hand holds it.
	c.target += Vector3{math.sin(t * 0.7) + math.sin(t * 1.13), math.sin(t * 0.83) + math.sin(t * 1.31), 0} * (0.0035 * math.distance(c.eye, c.target))
	least := ground_height(c.eye.x, c.eye.z) + 1.6
	c.eye.y = max(c.eye.y, least, WATER + 1.2)
	return
}

// The wolf runs over the sky, and ends where the sun is.
wolf_place :: proc "contextless" (bar: f32) -> (at, ahead: Vector3, size: f32) {
	if bar < 24 {
		k := (bar - 20) / 2
		return {-130 + 85 * k, 58 + 6 * math.sin(k * 3), -190}, {1, 0.04 * math.cos(k * 3), 0.10}, 32
	}
	eye := Vector3{0, 9, 60}
	jaws := eye + math.normalize(SUN) * 270
	k := part(bar, 24, 27.3)
	k = k * k * 0.5 + k * 0.5
	return jaws + Vector3{-84 * (1 - k) + 6, 8 * math.sin(k * 6) * (1 - k) - 2, 0} - Vector3{1.62, 1.36, 0} * 62, {1, 0, 0}, 62
}

// How much of the sun is gone
shadow_at :: proc "contextless" (bar: f32) -> f32 {
	return part(bar, 26.1, 27.75)
}

growth_at :: proc "contextless" (bar: f32) -> f32 {
	if bar < GROWTH {
		return 0
	}
	// It grows with each beat, and rests before the next.
	beat := min((bar - GROWTH) * 4, 46)
	whole := math.floor(beat)
	rest := beat - whole
	rest = 1 - (1 - rest) * (1 - rest) * (1 - rest)
	x := (whole + rest) / 46
	return x * (0.72 + 0.28 * x)
}

hunt_at :: proc "contextless" (bar: f32) -> (at: f32, rides: bool) { // from 0 to 1
	if bar >= 55.6 && bar < DAWN + 0.4 {
		return (bar - 55.6) / 4.8, true
	}
	k := (bar - g_hunt_from) / 5
	return k, k >= 0 && k < 1
}
