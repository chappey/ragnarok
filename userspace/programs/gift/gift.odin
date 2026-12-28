package gift

import "base:intrinsics"
import "lib:draw"
import "lib:draw/font"
import "lib:draw/gpu"
import "lib:fmt"
import "lib:ipc"
import "lib:math"
import "lib:ui/app"
import "lib:ui/keys"

/*
A gift, to be opened on Christmas.
	Escape or q  ends it
	m            silence, and back
	Space        holds it, and goes on
	1 to 8       go to one of its parts, and the arrows a bar on or back
	f            how fast it is
There is more to find.
*/

PICTURE_US :: 1_000_000 / 60

g_window, g_shown, g_corner: [2]int // the window, and how large the picture is in it and where
g_wide_most: int = 960 // our choice to begin with
g_rough: int // 1 if the machine is too slow even for a small picture
@(private="file")
g_drawn: int // pictures of this size
@(private="file")
g_piece: f64 // where the piece is, in frames of its music
@(private="file")
g_before_us: u64
@(private="file")
g_sound_from: f64 // the frame that was written when the stream had g_sound_count
@(private="file")
g_sound_count: u64
@(private="file")
g_paused, g_silent, g_shows_speed, g_cut: bool
@(private="file")
g_pointer: [2]int
@(private="file")
g_cost_us, g_every_us: f32
@(private="file")
g_sound_least: int = 1 << 20 // frames that waited at least, since the speed is shown
@(private="file")
g_marks: [16]struct {name: string, at, took: u64}
@(private="file")
g_mark_count: int

mark :: proc "contextless" (name: string) {
	if g_shows_speed && g_mark_count < len(g_marks) {
		m := &g_marks[g_mark_count]
		m.name, m.at = name, ipc.now_us()
		m.took = m.at - g_marks[g_mark_count - 1].at if g_mark_count > 0 else 0
		g_mark_count += 1
	}
}

app_text_height :: proc "contextless" () -> int {
	return app.g_grid.renderer.height
}

@(export, link_name="program_main")
program_main :: proc "c" (start: ^ipc.Start) -> ! {
	app.open(start, "gift")
	g_canvas.pixels = ([^]u32)(ipc.memory_new(WIDE_MOST * HIGH_MOST * size_of(u32) + 256))
	g_points = ([^]Point)(ipc.memory_new(POINTS_MOST * size_of(Point)))
	canvas_open()
	sky_open()
	tree_make()
	balls_hang()
	figures_open()
	land_open()
	open_measure()
	synth_open()
	music_open()
	work := ipc.memory_new(WORK_BYTES)
	memory := ipc.memory_new(GPU_BYTES)
	if solid_open(memory[:GPU_BYTES], work[:WORK_BYTES], ipc.now_us) != .None {
		ipc.exit("Not enough memory")
	}
	ipc.memory_free(work, WORK_BYTES)
	words_open()
	g_orbit = {yaw = 0, pitch = 0.05, away = 140, touched = -100}
	piece_seek(0)
	g_before_us = ipc.now_us()

	for {
		for event, key in app.next() {
			event_take(event, key)
		}
		now_us := ipc.now_us()
		passed := now_us - g_before_us
		g_before_us = now_us
		sound_fill()
		if !g_paused {
			clock_move(passed)
		}
		// The window manager has not taken the last picture yet, or nobody looks. Another one would be for nothing.
		is_taken := intrinsics.atomic_load(&ipc.g_window.changed) == 0
		if is_taken || app.is_picture_due() {
			picture_show()
			app.wait(now_us + PICTURE_US) // the display takes no more, and the user does not see more
		} else {
			app.wait(now_us + 1500)
		}
	}
}

bar_now :: proc "contextless" () -> f32 {
	return f32(g_piece / (4 * BEAT_FRAMES))
}

// -- Time: the picture goes by what is heard --

@(private="file")
piece_seek :: proc "contextless" (frame: f64) {
	g_piece = max(frame, 0)
	g_cut = true
	place := u64(g_piece)
	END :: REST_END * 4 * BEAT_FRAMES
	if place >= END {
		ROUND :: (REST_END - REST) * 4 * BEAT_FRAMES
		place = REST * 4 * BEAT_FRAMES + (place - END) % ROUND
	}
	music_seek(place)
	if app.g_sound != nil {
		ipc.audio_take_back(app.g_sound)
		g_sound_count = app.g_sound.written.count
	}
	g_sound_from = f64(place / BLOCK * BLOCK) + (g_piece - f64(place))
}

@(private="file")
clock_move :: proc "contextless" (passed_us: u64) {
	g_piece += f64(min(passed_us, 500_000)) * ipc.AUDIO_RATE / 1e6
	if app.g_sound == nil {
		return
	}
	read := intrinsics.atomic_load(&app.g_sound.read.count)
	if read <= g_sound_count {
		return
	}
	LATE :: 2400 // our choice: what is taken is not heard yet
	off := g_sound_from + f64(read - g_sound_count) - LATE - g_piece
	// The mixer takes many frames at once, so this is only right on average.
	g_piece += off if abs(off) > ipc.AUDIO_RATE / 3 else off * 0.03
}

@(private="file")
sound_fill :: proc "contextless" () {
	if app.g_sound == nil || g_paused {
		return
	}
	frames: [512]ipc.Frame
	if intrinsics.atomic_load(&app.g_sound.read.count) > g_sound_count {
		g_sound_least = min(g_sound_least, int(app.g_sound.written.count - intrinsics.atomic_load(&app.g_sound.read.count)))
	}
	AHEAD :: 62_000 // frames, of the 65,536 there is room for
	for _ in 0 ..< 24 { // a picture waits for no more than these
		s := app.g_sound
		if s.written.count - intrinsics.atomic_load(&s.read.count) > AHEAD - len(frames) {
			return
		}
		music_fill(frames[:])
		ipc.audio_write(s, app.g_sound_peer, frames[:], AHEAD)
	}
}

// -- Keys and mouse --

@(private="file")
event_take :: proc "contextless" (event: ipc.Event, key: keys.Key) {
	#partial switch event.kind {
	case .Close:
		ipc.exit()
	case .Button:
		if event.code == 1 { // the left one
			g_orbit.held = event.down
			if event.down && bar_now() >= REST {
				p := picture_place({int(event.x), int(event.y)})
				if at, away := view_place(&g_view, GOAT_AT + {0, 3, 0}); away > 0 && math.distance(at, p) < 700 / away + 8 {
					g_fire_from = bar_now()
				}
			}
		}
	case .Motion:
		at := [2]int{int(event.x), int(event.y)}
		moved := at - g_pointer
		g_pointer = at
		if g_orbit.held && bar_now() >= REST {
			g_orbit.yaw -= f32(moved.x) * 0.005
			g_orbit.pitch = clamp(g_orbit.pitch + f32(moved.y) * 0.004, -0.30, 1.35)
			g_orbit.touched = g_seconds_now
		}
	case .Wheel:
		g_orbit.away = clamp((orbit_away() if event.y > 0 else g_orbit.away) * math.pow(f32(0.9), f32(event.y)), 14, 190)
		g_orbit.touched = g_seconds_now
	}
	bar := bar_now()
	switch key {
	case 'q', keys.ESCAPE:
		ipc.exit()
	case 'm':
		g_silent = !g_silent
		if app.g_sound != nil {
			app.g_sound.softer = 1 << 16 if g_silent else 0
		}
	case ' ':
		g_paused = !g_paused
		piece_seek(g_piece)
	case 'f':
		g_shows_speed, g_sound_least = !g_shows_speed, 1 << 20
	case '1' ..= '8':
		PARTS_AT :: [8]f64{CODE, FLIGHT, WOLF, DARK, GROWTH, REVEAL, DAWN, REST}
		parts := PARTS_AT
		piece_seek(parts[int(key) - '1'] * 4 * BEAT_FRAMES)
	case keys.RIGHT:
		piece_seek(g_piece + 4 * BEAT_FRAMES)
	case keys.LEFT:
		piece_seek(g_piece - 4 * BEAT_FRAMES)
	case 'o':
		if bar >= DAWN + 1 {
			g_hunt_from = bar
		}
	case 'g':
		if bar >= DAWN {
			g_fire_from = bar
		}
	}
}

@(private="file")
picture_place :: proc "contextless" (at: [2]int) -> [2]f32 {
	return {f32(at.x - g_corner.x), f32(at.y - g_corner.y)} * (f32(g_canvas.width) / f32(max(g_shown.x, 1)))
}

// -- The window --

g_view: View // of the last picture

// Chooses the pixels of the picture for a window of this size. They are not more than `g_wide_most` in a row.
@(private="file")
canvas_fit :: proc "contextless" (t: draw.Surface) {
	g_window = {t.width, t.height}
	w := clamp(min(t.width, g_wide_most), 32, WIDE_MOST) &~ 3
	g_shown.x = w if t.width - w < 8 else min(t.width, SHOWN_MOST)
	g_shown.y = min(t.height, g_shown.x * 9 / 20)
	if t.height > t.width { // a high window gets a higher picture
		g_shown.y = g_shown.x * 3 / 4
	}
	h := clamp(g_shown.y * w / g_shown.x, 24, HIGH_MOST) &~ 3
	if g_shown.x == w {
		g_shown.y = h
	}
	@(static) depth: []i32
	if depth == nil {
		count := gpu.target_depth_count(WIDE_MOST, HIGH_MOST) + 64
		depth = ([^]i32)(ipc.memory_new(count * size_of(i32)))[:count]
	}
	g_canvas.width, g_canvas.height = w, h
	g_canvas.small_width, g_canvas.small_height = (w / SMALLER + 3) &~ 3, h / SMALLER
	g_canvas.depth = depth[:gpu.target_depth_count(w, h)]
	gpu.target_update(&g_gpu, g_screen, w, h, g_canvas.pixels[:w * h], g_canvas.depth)
	canvas_scale(g_shown.x)
	g_scale = f32(w) / 640
	font.text_resize(&app.g_grid.renderer, clamp(int(LABEL_SIZE * g_scale), 11, 24))
	g_corner = {(t.width - g_shown.x) / 2, (t.height - g_shown.y) / 2}
	words_fill(t.pixels, t.pitch * t.height, 0)
	g_cut = true
}

/*
Gives the picture as many pixels as the machine is fast enough for. That happens at a cut, where nobody sees it, or at once
if it is far too slow.
*/
@(private="file")
speed_fit :: proc "contextless" (is_cut: bool) -> bool {
	WISH_US :: 33_000 // our choice: with what the window manager does, more than 20 pictures a second
	// Below 736 little is won, as the lights cost the same.
	// At the end no cut comes any more, so after a while it recovers without one.
	SMALLEST :: 736
	recovers := bar_now() >= REST && g_drawn > 200 && (g_cost_us < 0.5 * WISH_US || g_canvas.width < SMALLEST && g_cost_us < 1.4 * WISH_US)
	if g_drawn < 12 || !is_cut && !recovers && (g_drawn < 25 || g_cost_us < 2 * WISH_US) {
		return false
	}
	if is_cut { // what comes is not what was: close to the tree there is more to draw
		CLOSER :: 1.45
		bar := bar_now()
		if bar >= 52 && bar < 53 || bar >= 64 && bar < 65 {
			g_cost_us *= CLOSER
		} else if bar >= 56 && bar < 57 || bar >= 68 && bar < 69 {
			g_cost_us /= CLOSER
		}
	}
	wide := clamp(int(f32(g_canvas.width) * math.sqrt(WISH_US / g_cost_us)), 480 if g_cost_us > 2 * WISH_US else SMALLEST, WIDE_MOST) / 32 * 32
	wide = clamp(wide, g_canvas.width * 2 / 3, g_canvas.width * 4 / 3)
	g_rough = 1 if wide <= 480 && g_cost_us > 2 * WISH_US else 0
	if abs(wide - g_canvas.width) * 8 < g_canvas.width || wide > g_window.x && g_canvas.width >= g_window.x - 8 {
		return false
	}
	g_wide_most = wide
	g_cost_us *= f32(wide * wide) / f32(g_canvas.width * g_canvas.width)
	g_drawn = 0
	return true
}
@(private="file")
picture_show :: proc "contextless" () {
	new, ok := app.picture_begin()
	if !ok || app.g_target.width < 64 || app.g_target.height < 48 {
		return
	}
	t := app.g_target
	began := ipc.now_us()
	g_mark_count = 0
	mark("")
	bar := bar_now()
	@(static) before: f32
	@(static) shot: int
	is_cut := false
	if now := shot_of(bar); now != shot || bar < before {
		shot = now
		is_cut = true
	}
	before = bar
	resized := speed_fit(is_cut)
	if new || t.width != g_window.x || t.height != g_window.y || resized {
		canvas_fit(t)
		resized = true
	}
	g_cut |= is_cut
	if bar >= REST {
		if !g_orbit.held && g_seconds_now - g_orbit.touched > 6 {
			g_orbit.yaw += 0.05 * clamp(bar * BAR - g_seconds_now, 0, 0.2)
		}
		c := camera_at(bar)
		g_view = view_make(c.eye, c.target, 0, f32(g_canvas.width) * c.focal, {f32(g_canvas.width), f32(g_canvas.height)} / 2, 0.5, 900)
		g_named = file_find(&g_view, picture_place(g_pointer)) if !g_orbit.held && g_pointer != 0 else -1
	} else {
		g_named = -1
	}
	picture_make(bar, g_cut)
	g_cut = false
	if g_shows_speed {
		speed_put(bar)
	}
	canvas_show(t.pixels, t.pitch, g_corner.x, g_corner.y, g_shown.x, g_shown.y)
	mark("show")
	if resized {
		app.picture_show(0, t.height)
	} else {
		app.picture_show(g_corner.y, g_corner.y + g_shown.y)
	}

	// How long it took, and how often there is one
	now := ipc.now_us()
	@(static) last: u64
	g_cost_us += (f32(now - began) - g_cost_us) * (0.12 if g_drawn > 0 else 1)
	if last != 0 {
		g_every_us += (f32(min(now - last, 500_000)) - g_every_us) * 0.1
	}
	last = now
	g_drawn += 1
}
// A new number after each cut
@(private="file")
shot_of :: proc "contextless" (bar: f32) -> int {
	CUTS :: [?]f32{8, 11, 14, 17, 20, 22, 24, 26, 28, 32, 34, 37, 41, 44, 48, 52, 56, 60, 64, 68, 72}
	count := 0
	for cut in CUTS {
		count += 1 if bar >= cut else 0
	}
	return count
}

@(private="file")
speed_put :: proc "contextless" (bar: f32) {
	text: [96]u8
	line := fmt.bprintf(text[:], "%i pictures/s, %i us each, %ix%i, bar %i, sound %i ms", int(1e6 / max(g_every_us, 1)), int(g_cost_us), g_canvas.width, g_canvas.height, int(bar), g_sound_least / 48)
	text_put(4, 4, line, 1, 1)
	for m, i in g_marks[:g_mark_count] {
		if i > 0 {
			text_put(4, 4 + app_text_height() * i, fmt.bprintf(text[:], "%s %i", m.name, int(m.took)), 1, 1)
		}
	}
}
