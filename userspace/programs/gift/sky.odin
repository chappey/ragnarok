package gift

import "base:intrinsics"
import "lib:math"

// What is behind everything: the sky with its lights, water that shows it again, and the snow that falls before it.

Vector3 :: math.Vector3

// Light and air at one moment. Colors of the sky are as the screen shows them, and light on the land is light.
Weather :: struct {
	zenith, middle, horizon: Vector3,
	to_sun, sun, sky, ground: Vector3, // what shines on the land
	fog:       f32,
	disc:      Vector3, // the sun itself
	disc_size: f32, // its radius, seen from 1 away
	halo:      Vector3,
	stars, aurora, snow: f32, // from 0 to 1
	tree:      f32, // how much light the tree gives
	water:     Vector3,
}

STARS_MOST :: 1500
SNOW_MOST  :: 5200
g_stars: [STARS_MOST]Point
g_flakes: [SNOW_MOST]Point // where they were at the start
g_falling: [SNOW_MOST]Point
g_waves: [256]i32 // a sine, of 1 << 12

sky_open :: proc "contextless" () {
	r := math.Random{state = 21}
	for &p in g_stars {
		d := math.random_direction_3(&r)
		if math.random_chance(&r, 0.4) { // the Milky Way
			d = math.normalize(d - Vector3{0.5, 0.45, 0.74} * math.dot(d, Vector3{0.5, 0.45, 0.74}) * 0.88)
		}
		d.y = abs(d.y)
		bright := math.random_unit(&r)
		bright *= bright * bright
		kind := math.random_int(&r, 0, 32) + (96 if bright > 0.8 else 64 if bright > 0.4 else 32 if bright > 0.1 else 0)
		p = {i16(d.x * 120 * PLACES), i16(d.y * 120 * PLACES), i16(d.z * 120 * PLACES), u8(kind), u8(8 + 12 * bright)}
	}
	for &p in g_flakes {
		p = {i16(math.random_int(&r, -32768, 32768)), i16(math.random_int(&r, -32768, 32768)), i16(math.random_int(&r, -32768, 32768)), u8(math.random_int(&r, 0, 64)), u8(math.random_int(&r, 9, 22))}
	}
	for &w, i in g_waves {
		w = i32(math.sin(f32(i) * math.TAU / 256) * 4096)
	}
}

wave :: #force_inline proc "contextless" (turn: i32) -> i32 { // of 256 steps
	return g_waves[turn & 255]
}

// The row in which the water ends, if it goes on for ever
horizon_row :: proc "contextless" (v: ^View) -> f32 {
	return v.middle.y + v.focal * v.ahead.y / max(v.up.y, 0.05)
}

// So high above the horizon, as a share of how far away it would be
sky_color :: proc "contextless" (w: ^Weather, high: f32) -> Vector3 {
	t := clamp(high * 1.5, 0, 1)
	return math.lerp(w.horizon, w.middle, min(t * 4, 1)) if t < 0.25 else math.lerp(w.middle, w.zenith, (t - 0.25) / 0.75)
}

sky_draw :: proc "contextless" (v: ^View, w: ^Weather, seconds: f32) {
	horizon := horizon_row(v)
	width := g_canvas.width
	for y in 0 ..< g_canvas.height {
		color := sky_color(w, (horizon - f32(y)) / v.focal)
		// Two shades take turns, so that no steps are seen.
		a, b := word_of(color + Vector3(0.0010)), word_of(color - Vector3(0.0010))
		if y & 1 == 1 {
			a, b = b, a
		}
		four := Four_Pixels{a, b, a, b}
		row := g_canvas.pixels[y * width:]
		#no_bounds_check for x := 0; x < width; x += 4 {
			intrinsics.unaligned_store((^Four_Pixels)(row[x:]), four)
		}
	}
	if w.stars > 0.01 {
		palette: Palette
		for &p, i in palette {
			STRENGTH :: [4]f32{0.34, 0.55, 0.85, 1}
			strength := STRENGTH
			waver := 0.8 + 0.2 * f32(wave(i32(seconds * 90) + i32(i) * 77)) / 4096
			p = word_of(Vector3{0.80, 0.88, 1.0} * (strength[i / 32] * waver * w.stars))
		}
		far := v^
		far.x[3], far.y[3], far.z[3] = 0, 0, 0
		points_draw(&far, g_stars[:], &palette, i64(45_000 * g_scale), 1, false)
	}
	end := clamp(int(horizon) + 8, 0, g_canvas.height)
	if w.aurora > 0.01 || w.halo != 0 {
		words_fill(raw_data(g_small[:]), g_canvas.small_width * g_canvas.small_height, 0)
		if w.aurora > 0.01 {
			aurora_draw(v, w.aurora, horizon, seconds)
			glow_spread(2)
		}
		if w.halo != 0 {
			at, away := view_place(v, v.eye + w.to_sun)
			if away > 0 {
				halo_add(at, w.disc_size * v.focal, w.halo)
			}
		}
		glow_add(0, end)
	}
	if w.disc_size > 0 && w.disc != 0 {
		at, away := view_place(v, v.eye + w.to_sun)
		if away > 0 {
			// It is never darker than the sky, so that it fades away at night.
			sky := sky_color(w, (horizon - at.y) / v.focal)
			circle_fill(at, w.disc_size * v.focal, word_of({max(w.disc.x, sky.x), max(w.disc.y, sky.y), max(w.disc.z, sky.z)}))
		}
	}
}

// Only what is also within the second circle, if there is one
circle_fill :: proc "contextless" (at: [2]f32, radius: f32, color: u32, within: [2]f32 = 0, within_radius: f32 = 0) {
	for y in max(int(at.y - radius), 0) ..= min(int(at.y + radius), g_canvas.height - 1) {
		d := f32(y) + 0.5 - at.y
		if half := radius * radius - d * d; half > 0 {
			half = math.sqrt(half)
			left, right := at.x - half, at.x + half
			if within_radius > 0 {
				e := f32(y) + 0.5 - within.y
				other := math.sqrt(max(within_radius * within_radius - e * e, 0))
				left, right = max(left, within.x - other), min(right, within.x + other)
			}
			from, to := clamp(int(left + 0.5), 0, g_canvas.width), clamp(int(right + 0.5), 0, g_canvas.width)
			words_fill(g_canvas.pixels[y * g_canvas.width + from:], max(to - from, 0), color)
		}
	}
}

// Light around a place in the picture, for g_small
halo_add :: proc "contextless" (at: [2]f32, radius: f32, color: Vector3) {
	cx, cy := i32(at.x / SMALLER), i32(at.y / SMALLER)
	r := i32(max(radius / SMALLER, 1))
	r2 := r * r * 3 + 6
	red, green, blue := i32(color.r * 255), i32(color.g * 255), i32(color.b * 255)
	#no_bounds_check for y in 0 ..< i32(g_canvas.small_height) {
		to := g_small[int(y) * g_canvas.small_width:]
		dy := (y - cy) * (y - cy)
		for x in 0 ..< i32(g_canvas.small_width) {
			part := (r2 << 8) / (r2 + (x - cx) * (x - cx) + dy)
			if part < 4 {
				continue
			}
			light := u32(red * part >> 8) << 16 | u32(green * part >> 8) << 8 | u32(blue * part >> 8)
			to[x] = light_sum(to[x], light)
		}
	}
}

light_sum :: #force_inline proc "contextless" (a, b: u32) -> u32 {
	sum := intrinsics.simd_saturating_add(transmute(Bytes)Four_Pixels{a, 0, 0, 0}, transmute(Bytes)Four_Pixels{b, 0, 0, 0})
	return intrinsics.simd_extract(transmute(Four_Pixels)sum, 0)
}

// Curtains of light: each has a sharp edge below and fades upwards, from green to violet.
@(private="file")
aurora_draw :: proc "contextless" (v: ^View, strength, horizon, seconds: f32) {
	yaw := math.atan2(v.ahead.x, -v.ahead.z)
	turn_from := i32((yaw - v.middle.x / v.focal) * 65536 / math.TAU * 4)
	turn_step := i32(SMALLER / v.focal * 65536 / math.TAU * 4)
	w, h := g_canvas.small_width, g_canvas.small_height
	t := i32(seconds * 64)
	base := i32(horizon / SMALLER * 256)
	focal := i32(v.focal / SMALLER)
	power := i32(strength * 256)
	#no_bounds_check for x in 0 ..< w {
		a := turn_from + turn_step * i32(x)
		for curtain in i32(0) ..< 3 {
			b := a + curtain * 21000
			// How high it hangs, and how bright it is
			high := focal * (74 + curtain * 34) + focal * (wave(b >> 8 + t >> 4) * 3 + wave(b >> 6 - t >> 3 + curtain * 60) * 2 + wave(b >> 5 + t >> 2)) >> 9
			bright := 1700 + wave(b >> 7 - t >> 3 + curtain * 90) + wave(b >> 5 + t >> 2) >> 1 + wave(b >> 3 - t >> 1) >> 2
			bright = clamp(bright, 0, 4096) * power >> 8
			bright = bright * (2700 + wave(b >> 2 + t + wave(b >> 7 + t >> 2) >> 4) >> 1 + wave(b >> 3 - t + wave(b >> 5 - t >> 1) >> 5) >> 1 + wave(b >> 1 - t * 2) >> 2) >> 12 // rays
			if bright < 100 {
				continue
			}
			long := focal * (58 + (wave(b >> 4 + t >> 2 + 40) + 4096) >> 7) >> 8 + 1
			foot := (base - high) >> 8
			for y in max(foot - long, 0) ..< min(foot + 3, i32(h)) {
				up := foot - y // rows above its edge
				part := (3 + up) * 64 if up < 0 else 256 - up * 256 / long
				part = part * part >> 8 * bright >> 12
				violet := clamp(up * 256 / long, 0, 256)
				red := part * (16 + violet * 120 >> 8) >> 8
				green := part * (140 - violet * 118 >> 8) >> 8
				blue := part * (70 + violet * 80 >> 8) >> 8
				at := int(y) * w + x
				g_small[at] = light_sum(g_small[at], u32(red) << 16 | u32(green) << 8 | u32(blue))
			}
		}
	}
}

// -- Water --

WATER_MARK :: 0x0100_0000 // in a pixel: what stands above the water is seen here

// How far away the water is in each row, for a camera that does not lean to a side
@(private="file")
water_away :: proc "contextless" (v: ^View, y: int) -> f32 {
	down := v.ahead.y + v.up.y * (v.middle.y - f32(y) - 0.5) / v.focal
	return (WATER - v.eye.y) / down if down < -0.0001 else 0
}

// Marks what is water once the land is there.
water_mark :: proc "contextless" (v: ^View) {
	width := g_canvas.width
	from := clamp(int(horizon_row(v)), 0, g_canvas.height)
	for y in from ..< g_canvas.height {
		away := water_away(v, y)
		if away <= 0.3 {
			continue
		}
		by := i64(f32(1 << 30) / (away * PLACES))
		level := i32(clamp(v.depth_from - (v.depth_by * by) >> 16, 0, FAR_DEPTH - 1))
		levels := #simd[4]i32{level, level, level, level}
		marks := Four_Pixels{WATER_MARK, WATER_MARK, WATER_MARK, WATER_MARK}
		colors, depths := g_canvas.pixels[y * width:], raw_data(g_canvas.depth[y * width:])
		#no_bounds_check for x := 0; x < width; x += 4 {
			there := intrinsics.unaligned_load((^#simd[4]i32)(depths[x:]))
			nearer := intrinsics.simd_lanes_gt(there, levels)
			intrinsics.unaligned_store((^#simd[4]i32)(depths[x:]), intrinsics.simd_select(nearer, levels, there))
			old := intrinsics.unaligned_load((^Four_Pixels)(colors[x:]))
			intrinsics.unaligned_store((^Four_Pixels)(colors[x:]), intrinsics.simd_select(nearer, marks, old))
		}
	}
}

/*
Shows in the water what stands above it, by turning the picture upside down. What is far away turns at the horizon, and the
tree at the row where the water in front of it is.
*/
water_mirror :: proc "contextless" (v: ^View, w: ^Weather, seconds: f32) {
	width, height := g_canvas.width, g_canvas.height
	horizon := horizon_row(v)
	first := clamp(int(horizon), 0, height)
	if first >= height {
		return
	}
	turns: [WIDE_MOST / 4]i32
	place, away := view_place(v, {0, WATER, 0})
	reach := v.focal * 30 / max(away, 1)
	// Between the two rows the picture bends, which is seen if they are far apart: as the camera comes close or up.
	level := f32(0)
	if away > 26 {
		level = 1 - math.smoothstep(f32(0.13), 0.28, (place.y - horizon) / f32(height))
	}
	for &turn, i in turns[:width / 4] {
		share := f32(0)
		if level > 0 {
			share = level - level * math.smoothstep(reach * 0.8, reach * 1.8, abs(f32(i * 4) - place.x))
		}
		turn = i32(horizon + (max(place.y, horizon) - horizon) * share)
	}
	tint := word_of(w.water)
	tints := transmute(Bytes)Four_Pixels{tint, tint, tint, tint}
	marks := Four_Pixels{WATER_MARK, WATER_MARK, WATER_MARK, WATER_MARK}
	COLORS :: Four_Pixels{0xFFFFFF, 0xFFFFFF, 0xFFFFFF, 0xFFFFFF}
	HALF   :: Four_Pixels{0x7F7F7F, 0x7F7F7F, 0x7F7F7F, 0x7F7F7F}
	FOURTH :: Four_Pixels{0x3F3F3F, 0x3F3F3F, 0x3F3F3F, 0x3F3F3F}
	EIGHTH :: Four_Pixels{0x1F1F1F, 0x1F1F1F, 0x1F1F1F, 0x1F1F1F}
	SIXTEENTH :: Four_Pixels{0x0F0F0F, 0x0F0F0F, 0x0F0F0F, 0x0F0F0F}
	t := i32(seconds * 256)
	for y in first ..< height {
		away := i32(clamp(water_away(v, y), 1, 1000) * 16)
		// Waves are as large as they are near
		near := i32(y - first)
		side := (wave(away * 2 + t >> 1) * near >> 17) + (wave(away * 5 - t) * near >> 18)
		rise := (wave(away * 3 + t) + wave(away * 11 - t * 2)) * near >> 18
		deep := near * 256 / max(i32(height - first), 1)
		// The steeper the look, the less comes back: from 15 of 16 down to half. Rows take turns between two steps.
		dither := [4]i32{0, 24, 8, 16}
		share := clamp((190 - deep) * 7 + dither[y & 3] * 8, 0, 7 * 190) / 190
		// Above the picture there is only sky, into which the rest goes over in four steps.
		reached := clamp((i32(2 * first - y) + dither[(y + 1) & 3]) * 4 / i32(height / 5), 0, 4)
		sky := word_of(sky_color(w, (f32(y) - horizon) / v.focal))
		above := Four_Pixels{sky, sky, sky, sky}
		row := g_canvas.pixels[y * width:]
		#no_bounds_check for x := 0; x < width; x += 4 {
			old := intrinsics.unaligned_load((^Four_Pixels)(row[x:]))
			is_water := intrinsics.simd_lanes_eq(old & marks, marks)
			if intrinsics.simd_reduce_or(is_water) == 0 {
				continue
			}
			turn := turns[x / 4]
			from := 2 * turn - i32(y) if i32(y) >= turn else 2 * i32(first) - i32(y)
			from = max(min(from + rise, i32(y) - 1, i32(first) - 1 if turn <= i32(first) else i32(height)), 0)
			at := clamp(x + int(side), 0, width - 4)
			seen := above
			if left := reached if turn <= i32(first) else 4; left > 0 {
				seen = intrinsics.unaligned_load((^Four_Pixels)(g_canvas.pixels[int(from) * width + at:]))
				if left < 4 {
					half := intrinsics.simd_shr(seen, Four_Pixels{1, 1, 1, 1}) & HALF + intrinsics.simd_shr(above, Four_Pixels{1, 1, 1, 1}) & HALF
					rest := above if left == 1 else seen
					seen = half if left == 2 else intrinsics.simd_shr(half, Four_Pixels{1, 1, 1, 1}) & HALF + intrinsics.simd_shr(rest, Four_Pixels{1, 1, 1, 1}) & HALF
				}
			}
			light := intrinsics.simd_shr(seen, Four_Pixels{1, 1, 1, 1}) & HALF
			if share & 4 != 0 {
				light += intrinsics.simd_shr(seen, Four_Pixels{2, 2, 2, 2}) & FOURTH
			}
			if share & 2 != 0 {
				light += intrinsics.simd_shr(seen, Four_Pixels{3, 3, 3, 3}) & EIGHTH
			}
			if share & 1 != 0 {
				light += intrinsics.simd_shr(seen, Four_Pixels{4, 4, 4, 4}) & SIXTEENTH
			}
			sum := intrinsics.simd_saturating_add(transmute(Bytes)light, tints)
			sum = intrinsics.simd_saturating_add(sum, transmute(Bytes)(old & COLORS))
			intrinsics.unaligned_store((^Four_Pixels)(row[x:]), intrinsics.simd_select(is_water, transmute(Four_Pixels)sum, old))
		}
	}
}

// -- Snow --

/*
Flakes fill a box around the camera that is 64 wide. A place has 16 bits, and what leaves the box on one side comes back on
the other just because the bits run over.
*/
snow_draw :: proc "contextless" (v: ^View, strength, seconds: f32, count: int, blows: Vector3 = {5, -2.6, 2}) {
	STEP :: 4 // times finer than PLACES
	if strength < 0.01 {
		return
	}
	moved := (blows * seconds - v.eye) * (PLACES * STEP)
	mx, my, mz := i32(i64(moved.x)), i32(i64(moved.y)), i32(i64(moved.z))
	t := i32(seconds * 40)
	flakes := g_falling[:min(count, SNOW_MOST)]
	#no_bounds_check for &p, i in flakes {
		from := g_flakes[i]
		sway := wave(t + i32(i) * 37) >> 3
		p = {i16(i32(from.x) + mx + sway), i16(i32(from.y) + my), i16(i32(from.z) + mz + sway), from.kind, from.big}
	}
	palette: Palette
	for &p, i in palette {
		p = word_of(Vector3{0.80, 0.88, 1.0} * (strength * (0.25 + 0.55 * f32(i % 64) / 64)))
	}
	near := v^
	for i in 0 ..< 3 {
		near.x[i], near.y[i], near.z[i] = near.x[i] / STEP, near.y[i] / STEP, near.z[i] / STEP
	}
	near.x[3], near.y[3], near.z[3] = 0, 0, 0
	points_draw(&near, flakes, &palette, i64(v.focal * 0.018 * 512))
}
