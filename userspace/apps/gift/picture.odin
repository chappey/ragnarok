package gift

import "lib:fmt"
import "lib:math"

// One picture of the piece, from the back to the front.

CODE_AT :: Vector3{-24, 13, 452}

g_ring: [900]Point

picture_make :: proc "contextless" (bar: f32, cut: bool) {
	seconds := bar * BAR
	g_seconds_now = seconds
	weather := weather_at(bar)
	w := &weather
	if k, rides := hunt_at(bar); rides { // the sky makes way for them
		w.aurora *= 1 - 0.65 * min(part(k, 0, 0.12), 1 - part(k, 0.9, 1))
	}
	c := camera_at(bar)
	width, height := f32(g_canvas.width), f32(g_canvas.height)
	v := view_make(c.eye, c.target, 0, width * c.focal, {width / 2, height / 2}, 0.5, 900)
	g_growth = growth_at(bar)
	flash := math.exp(-max(bar - REVEAL, 0) * 3.2) if bar >= REVEAL else 0
	touch := math.exp(-max(bar - GROWTH, 0) * 2.6) if bar >= GROWTH else 0
	if bar >= REVEAL && bar < REST { // the tree breathes with the beat
		w.tree *= 1 + 0.12 * math.exp(-(bar * 4 - math.floor(bar * 4)) * 4)
	}
	w.tree += touch * 0.5 + flash * 0.8
	if bar >= DARK && bar < GROWTH { // the spark is the only light
		w.tree = 0.10 * part(bar, 30.5, 32)
	}

	// The sky, and what happens to the sun
	sky_draw(&v, w, seconds)
	mark("sky")
	if gone := shadow_at(bar); gone > 0 && bar < DARK {
		at, _ := view_place(&v, v.eye + w.to_sun)
		radius := w.disc_size * v.focal
		side := (1 - ease(gone)) * 2.2 * radius
		circle_fill(at - {side, side * 0.10}, radius * 1.03, word_of(w.horizon * 0.12), at, radius + 1.5)
	}
	depth_clear()
	land_light(w, cut)
	mark("light")
	land_draw(&v, w, bar > GROWTH, bar >= DAWN)
	mark("land")
	metal_draw(&v, w, 1 if bar >= REVEAL else 0, ease(part(bar, REVEAL - 0.06, REVEAL + 0.25)), seconds)
	if bar >= FLIGHT + 0.2 && bar < WOLF {
		at := raven_place(bar)
		size := f32(1.5) if bar < 14 || bar >= 17 else 2.0
		raven_draw(&v, w, at, raven_place(bar + 0.05) - at, size, seconds * 1.5)
	}
	if bar >= 66 { // two of them come back, as they do each morning
		for i in 0 ..< 2 {
			a := seconds * 0.30 + f32(i) * 2.6
			at := around(a, 34 + 6 * f32(i), 50 + 9 * f32(i) + 3 * math.sin(seconds * 0.5 + f32(i)))
			raven_draw(&v, w, at, around(a + 0.05, 34 + 6 * f32(i), 50 + 9 * f32(i)) - at, 1.7, seconds * 1.3 + f32(i) * 0.4)
		}
	}
	water_mark(&v)
	mark("solid")

	if bar >= GROWTH {
		tree_draw(&v, bar, seconds, flash)
	}
	mark("tree")
	if bar >= WOLF && bar < DARK {
		wolf_draw(&v, bar, seconds)
	}
	if k, rides := hunt_at(bar); rides {
		hunt_draw(&v, k, seconds)
	}
	if g_fire_from < bar {
		fire_draw(&v, bar, seconds)
	}
	if touch > 0.02 {
		ring_draw(&v, (bar - GROWTH) * 34, 0.6, touch)
	}
	if bar >= REVEAL && bar < REVEAL + 3 {
		ring_draw(&v, (bar - REVEAL) * 90, 1.5, 1 - part(bar, REVEAL, REVEAL + 3))
	}
	mark("figures")
	water_mirror(&v, w, seconds)
	mark("water")
	if bar >= 29.4 && bar < GROWTH + 0.3 {
		spark_draw(&v, bar)
	}
	snow_draw(&v, w.snow, seconds, SNOW_MOST if g_rough == 0 else SNOW_MOST / 2)
	if bar < 8.5 {
		shown := part(bar, 0.6, 5.3)
		lights_draw(&v, &g_code, CODE_AT, {1, 0, 0}, 1.01 * shown, max(bar - 4.7, 0) * BAR, Vector3{0.62, 0.86, 1.0} * (1 - part(bar, 7.4, 8.5)), seconds)
	}
	if bar >= 72.6 && bar < 81 {
		lights_draw(&v, &g_greeting, {58, 42, 0}, {1, 0, 0}, 2.2 * part(bar, 72.6, 74.6), max(bar - 77, 0) * BAR, Vector3{1.0, 0.92, 0.72} * (1 - part(bar, 79, 81)), seconds, bar < 77)
	}
	mark("snow")

	// All that is bright shines on what is around it.
	least := max(w.horizon.r, w.middle.r, w.horizon.b) * 255
	glow_take(u8(clamp(least + 10, 60, 225)))
	if flash > 0.01 {
		if at, away := view_place(&v, {0, TREE_HIGH + 3, 0}); away > 0 {
			halo_add(at, (20 + 260 * (1 - flash)) * g_scale, Vector3{1.0, 0.80, 0.48} * flash)
		}
	}
	if touch > 0.02 {
		if at, away := view_place(&v, {0, 0.8, 0}); away > 0 {
			halo_add(at, 24 * g_scale, Vector3{1.0, 0.74, 0.36} * touch)
		}
	}
	if bar >= 29.4 && bar < GROWTH {
		if at, away := view_place(&v, spark_place(bar)); away > 0 {
			halo_add(at, 7 * g_scale, Vector3{0.60, 0.42, 0.20})
		}
	}
	if gone := shadow_at(bar); gone > 0.8 { // a ring of light around the dark, and then none
		at, _ := view_place(&v, v.eye + math.normalize(SUN))
		ends := 1 - part(bar, DARK, DARK + 0.55)
		if ends > 0 && bar < DARK {
			halo_add(at, w.disc_size * v.focal * 0.8, Vector3{0.80, 0.42, 0.20} * (part(gone, 0.8, 1) * ends))
		}
	}
	glow_spread(3)
	glow_add()
	if bar >= 27.75 && bar < DARK { // it is swallowed
		at, _ := view_place(&v, v.eye + math.normalize(SUN))
		circle_fill(at, w.disc_size * v.focal * 1.02, 0x030202)
	}
	mark("glow")
	captions_put(&v, bar)
	fade := min(part(bar, 0, 0.5), 1 - part(bar, DARK - 0.12, DARK) if bar < DARK else part(bar, DARK, DARK + 0.8))
	if fade < 1 {
		canvas_fade(u32(fade * 256))
	}
	mark("text")
}

canvas_fade :: proc "contextless" (share: u32) {
	for &p in g_canvas.pixels[:g_canvas.width * g_canvas.height] {
		p = (p & 0xFF00FF) * share >> 8 & 0xFF00FF | (p & 0xFF00) * share >> 8 & 0xFF00
	}
}

// -- The tree --

tree_draw :: proc "contextless" (v: ^View, bar, seconds, flash: f32) {
	twinkle: [32]f32
	for &x, i in twinkle {
		x = 0.72 + 0.28 * f32(wave(i32(seconds * (30 + f32(i * 7 % 13) * 5)) + i32(i) * 41)) / 4096
	}
	// On each beat a wave of light runs up.
	beat := bar * 4
	sweep := beat / 2 - math.floor(beat / 2)
	sweeps := f32(0.9) if bar >= REVEAL && bar < DAWN else f32(0.35) if bar >= DAWN else 0
	pointed := g_files[g_named].branch if g_named >= 0 else -1
	for &b, number in g_branches[:g_branch_count] {
		count, fresh := branch_grown(&b, g_growth)
		if count == 0 || !view_sees(v, b.center, b.radius) {
			continue
		}
		away := max(math.distance(b.center, v.eye) - (b.radius if b.part == .Trunk else b.radius * 0.5), 5)
		// Far away many lights share a pixel, so each is weaker.
		gain := clamp(math.pow(26 / away, f32(1.45)), 0.06, 1) * min(1.35 * math.pow(v.focal / 609, f32(1.1)), 1.4)
		if b.part == .Trunk {
			gain *= 0.8
		}
		shift := b.tip.y / TREE_HIGH - sweep * 1.3
		gain *= 1 + sweeps * math.exp(-shift * shift * 60) + flash * 1.5
		if number == pointed {
			gain *= 2.4
		} else if pointed >= 0 {
			gain *= 0.55
		}
		body, accent, tip: Vector3
		tip = {1.0, 0.86, 0.58}
		switch b.part {
		case .Root:    body, accent = {0.85, 0.42, 0.14}, {1.0, 0.70, 0.30}
		case .Trunk:   body, accent = {0.20, 0.42, 0.90}, {0.55, 0.80, 1.0}
		case .Library: body = {0.26, 0.62, 0.22}
		case .Program: body = {0.52, 0.58, 0.14}
		}
		if b.part == .Library || b.part == .Program {
			ACCENTS :: [5]Vector3{{1.0, 0.24, 0.14}, {1.0, 0.70, 0.22}, {0.30, 0.62, 1.0}, {1.0, 0.42, 0.66}, {1.0, 0.95, 0.80}}
			accents := ACCENTS
			accent = accents[b.hue % 5]
		}
		palette: Palette
		body *= 255 * gain
		accent *= 255 * gain * 1.5
		tip *= 255 * gain * 1.6
		for &p, i in palette {
			color := body if i < 32 else accent if i < 64 else tip
			k := twinkle[i & 31]
			p = u32(min(color.r * k, 255)) << 16 | u32(min(color.g * k, 255)) << 8 | u32(min(color.b * k, 255))
		}
		points := g_points[b.first:]
		large := i64(v.focal * 0.045 * 512)
		step := 1 + g_rough / 2
		points_draw(v, points[:count - fresh], &palette, large, step)
		if fresh > 0 { // what has just come is still hot
			for &p, i in palette {
				p = word_of(Vector3{1.0, 0.80, 0.45} * min(gain * 2.6 * twinkle[i & 31], 1))
			}
			points_draw(v, points[count - fresh:count], &palette, large * 3 / 2, 1)
		}
	}
}

// -- Lights that run --

wolf_draw :: proc "contextless" (v: ^View, bar, seconds: f32) {
	at, ahead, size := wolf_place(bar)
	bites := ease(part(bar, 25.6, 26.8)) * (1 - ease(part(bar, 27.2, 27.7)))
	wolf_pose(&g_wolf, {stride = seconds * 1.6, jaw = bites})
	comes := part(bar, 20.2, 21.8) // stars, and then a wolf
	palette: Palette
	for &p, i in palette {
		k := 0.75 + 0.25 * f32(wave(i32(seconds * 160) + i32(i) * 53)) / 4096
		strength := (0.42 * part(comes, 0.5, 1)) if i < 32 else (0.30 * part(comes, 0.3, 0.7)) if i < 64 else 1 * part(comes, 0, 0.25)
		p = word_of(Vector3{0.62, 0.78, 1.0} * (k * strength) if i < 64 else Vector3{1, 0.95, 0.90} * strength)
	}
	figure_draw(v, &g_wolf, at, ahead, size, &palette, i64(v.focal * 0.0085 * size * 512))
	// One eye
	head := g_wolf.bones[5].from + {0.13, 0.065, 0}
	eye := at + math.normalize(ahead) * (head.x * size) + {0, head.y * size, 0.1 * size}
	if place, away := view_place(v, eye); away > 0 && comes >= 1 && place.x > 0 && place.x < f32(g_canvas.width) && place.y > 0 && place.y < f32(g_canvas.height) {
		disc_add(int(place.x), int(place.y), int(5 * g_scale), 0xFF5020)
	}
}

// Those who ride through the nights of Yule: one with eight legs is ahead of them.
hunt_draw :: proc "contextless" (v: ^View, k, seconds: f32) {
	SIZE :: 9.5
	palette: Palette
	fades := min(part(k, 0, 0.08), 1 - part(k, 0.9, 1))
	for number in 0 ..< 9 {
		behind := f32(number) * 0.058 + (0.03 if number > 0 else 0)
		t := k * 1.55 - behind
		place :: proc "contextless" (t: f32, number: int) -> Vector3 {
			row := f32(number % 3) - 1
			return {-155 + 310 * t, 50 + 24 * math.sin(clamp(t, 0, 1) * math.PI) + row * 6 * f32(min(number, 1)), -40 + 34 * math.sin(t * 2.4) + row * 9}
		}
		if t < 0 || t > 1.05 {
			continue
		}
		at, next := place(t, number), place(t + 0.01, number)
		stride := seconds * 1.55 + f32(number) * 0.37
		color := Vector3{1.0, 0.80, 0.42} if number == 0 else Vector3{0.42, 0.74, 1.0} if number % 2 == 0 else Vector3{0.50, 1.0, 0.82}
		for &p, i in palette {
			waver := 0.75 + 0.25 * f32(wave(i32(seconds * 140) + i32(i) * 53)) / 4096
			p = word_of(color * (fades * waver * (0.50 if i < 32 else 0.25 if i < 64 else 1) * (0.5 if number == 3 || number == 6 else 1)))
		}
		f := &g_steed
		size := f32(SIZE)
		if number == 0 {
			steed_pose(f, {stride = stride}, 8, true)
			size *= 1.35
		} else if number == 3 || number == 6 {
			f = &g_wolf
			wolf_pose(f, {stride = stride * 1.2, jaw = 0.3})
		} else {
			f = &g_rider
			steed_pose(f, {stride = stride}, 4, false)
		}
		figure_draw(v, f, at, next - at, size, &palette, i64(v.focal * 0.13 * 512))
	}
}

spark_draw :: proc "contextless" (v: ^View, bar: f32) {
	for i in 0 ..< 160 { // and where it has been
		b := bar - f32(i) * 0.003
		if b < 29.4 {
			break
		}
		if at, away := view_place(v, spark_place(b)); away > 0 && at.x > 0 && at.y > 0 && at.x < f32(g_canvas.width) && at.y < f32(g_canvas.height) {
			k := f32(160 - i) / 160
			k *= k
			disc_add(int(at.x), int(at.y), int(g_scale * (9 if i == 0 else 5 * k)), word_of(Vector3{1.0, 0.78, 0.42} * (k if i == 0 else k * 0.20)))
		}
	}
}

// A circle of light that runs over the ground
ring_draw :: proc "contextless" (v: ^View, radius, wide, strength: f32) {
	for &p, i in g_ring {
		hash := f32(u32(i) * 2654435769 >> 16) / 65536
		s, c := math.sincos(f32(i) * math.TAU / len(g_ring))
		r := radius - hash * wide * (2 + radius * 0.06)
		x, z := s * r, c * r
		if abs(x) > 126 || abs(z) > 126 {
			p.kind, p.y = 127, -32000
			continue
		}
		y := max(ground_height(x, z), WATER) + 0.25
		p = {i16(x * PLACES), i16(y * PLACES), i16(z * PLACES), u8(hash * 100), 20}
	}
	palette: Palette
	for &p, i in palette {
		p = word_of(Vector3{1.0, 0.76, 0.40} * (strength * strength * (1 - f32(i) / 127)))
	}
	points_draw(v, g_ring[:], &palette, i64(v.focal * 0.10 * 512))
}

fire_draw :: proc "contextless" (v: ^View, bar, seconds: f32) {
	burns := (bar - g_fire_from) * BAR
	strength := min(burns / 3, 1) * (1 - part(burns, 26, 34))
	if strength <= 0 {
		return
	}
	for &p, i in g_ring {
		hash := i32(u32(i) * 2654435769 >> 16)
		life := seconds * (0.7 + f32(hash & 255) / 500) + f32(hash & 1023) / 1024
		life -= math.floor(life)
		x := (f32(hash >> 3 & 255) / 255 - 0.42) * 3.8
		z := (f32(hash >> 7 & 255) / 255 - 0.5) * 1.2
		p = {
			i16((GOAT_AT.x + x * (1 - 0.5 * life) + 0.35 * f32(wave(i32(life * 300) + hash)) / 4096) * PLACES),
			i16((GOAT_AT.y + 0.8 + (life * life + life) * 3.6 * strength + f32(hash >> 5 & 127) / 60) * PLACES),
			i16((GOAT_AT.z + z) * PLACES), u8(life * 127), u8(16 + 14 * (1 - life)),
		}
	}
	palette: Palette
	for &p, i in palette {
		t := f32(i) / 127
		p = word_of(Vector3{1, 0.62 * (1 - t), 0.22 * (1 - t) * (1 - t)} * ((1 - t) * strength * 0.9))
	}
	points_draw(v, g_ring[:], &palette, i64(v.focal * 0.22 * 512))
}

// -- What is written --

SNOW_WHITE :: Vector3{0.90, 0.94, 1.0}

captions_put :: proc "contextless" (v: ^View, bar: f32) {
	high := app_text_height()
	low := g_canvas.height - high * 3 / 2
	buffer, number: [96]u8
	if bar > GROWTH + 0.4 && bar < REVEAL - 0.05 {
		count := 0
		for &b in g_branches[:g_branch_count] {
			grown, _ := branch_grown(&b, g_growth)
			count += grown
		}
		text_middle(low, number_put(number[:], count), {1.0, 0.86, 0.58}, there(bar, GROWTH + 0.4, REVEAL - 0.05))
	}
	if bar > GROWTH + 0.6 && bar < REVEAL - 1 || bar > 52.2 && bar < 55.8 {
		labels_put(v, there(bar, GROWTH + 0.6, REVEAL - 1) if bar < REVEAL else there(bar, 52.2, 55.8))
	}
	if bar > 60.6 && bar < 64 {
		line := fmt.bprintf(buffer[:], "%s lines of code", number_put(number[:], g_line_count))
		text_middle(low - high, line, SNOW_WHITE, there(bar, 60.6, 64))
		text_middle(low, "and each of them is one of these lights", SNOW_WHITE, there(bar, 61.4, 64))
	}
	if bar > 76.6 && bar < 81 {
		text_middle(low, "drag to look around, wheel to come closer, point at a branch", SNOW_WHITE, there(bar, 76.6, 81) * 0.9)
	}
	if bar >= REST && g_named >= 0 {
		f := &g_files[g_named]
		b := &g_branches[f.branch]
		line := fmt.bprintf(buffer[:], "%s/%s%s  %s", b.name, f.name, "" if has_ending(f.name) else ".odin", number_put(number[:], f.lines))
		if at, away := view_place(v, f.center); away > 0 {
			x := clamp(int(at.x + 8 * g_scale), 2, g_canvas.width - text_wide(line) - 2)
			disc_add(int(at.x), int(at.y), int(6 * g_scale), 0xFFE0A0)
			text_put(x, clamp(int(at.y) - high, 2, g_canvas.height - high), line, {1, 0.95, 0.85}, 1)
		}
	}
}

// The folders whose branches are in front, but never one name over another
labels_put :: proc "contextless" (v: ^View, strength: f32) {
	Label :: struct {x, y, wide: int}
	done: [9]Label
	count := 0
	r_high := app_text_height()
	for &b in g_branches[:g_branch_count] {
		grown, _ := branch_grown(&b, g_growth)
		if grown < b.count / 2 || b.lines < 900 || count == len(done) {
			continue
		}
		at, away := view_place(v, b.tip)
		from_eye := math.distance(b.tip, v.eye)
		if away <= 1 || from_eye > math.length(math.Vector2{v.eye.x, v.eye.z}) - 1 && b.part != .Trunk || from_eye < 5 {
			continue
		}
		name := b.name
		for part in ([3]string{"userspace/lib/", "userspace/programs/", "userspace/"}) {
			if begins(name, part) {
				name = name[len(part):]
				break
			}
		}
		x, y := int(at.x + 6 * g_scale), int(at.y) - r_high / 2
		wide := text_wide(name)
		if x < 6 || x + wide > g_canvas.width - 6 || y < 6 || y > g_canvas.height - r_high * 3 {
			continue
		}
		free := true
		for l in done[:count] {
			if x < l.x + l.wide + 8 && l.x < x + wide + 8 && abs(y - l.y) < r_high {
				free = false
			}
		}
		if !free {
			continue
		}
		done[count] = {x, y, wide}
		count += 1
		disc_add(int(at.x), int(at.y), int(4 * g_scale), 0xFFE8C0)
		text_put(x, y, name, {1.0, 0.95, 0.86}, strength)
	}
}

// The file whose lights are nearest to a place in the picture
file_find :: proc "contextless" (v: ^View, place: [2]f32) -> int {
	reach := 14 * g_scale
	best, nearest := -1, reach * reach
	for &f, i in g_files[:g_file_count] {
		at, away := view_place(v, f.center)
		if away <= 0 || f.lines < 20 {
			continue
		}
		d := at - place
		if far := d.x * d.x + d.y * d.y + away * 0.6; far < nearest + 40 && d.x * d.x + d.y * d.y < reach * reach && (best < 0 || far < nearest) {
			best, nearest = i, far
		}
	}
	return best
}
